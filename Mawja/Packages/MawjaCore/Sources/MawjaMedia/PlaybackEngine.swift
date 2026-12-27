#if canImport(AVFoundation)
import AVFoundation
import CAudioSupport
import MawjaCore

/// Live preview. A dedicated thread runs the same renderer as the exporter ahead of time into a
/// lock-free ring; the realtime callback only copies samples out of it.
public final class PlaybackEngine: @unchecked Sendable {
    public struct Levels: Equatable, Sendable {
        public var peakL: Float = 0, peakR: Float = 0, rmsL: Float = 0, rmsR: Float = 0
        /// The mix went over full scale and the safety limiter had to catch it.
        public var clipped = false
        public init() {}
    }

    /// Render-ahead: long enough to ride out scheduling hiccups, short enough for live sliders.
    private static let target: Int32 = 6144
    private static let block = 512

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode!
    private let ring: OpaquePointer
    private let condition = NSCondition()

    // Guarded by `condition`.
    private var renderer: ProjectRenderer?
    private var plan: RenderPlan?
    private var pendingSeek: Int?
    private var wantsPlay = false
    private var quit = false
    private var baseFrame = 0
    private var baseIndex: Int64 = 0
    private var finished = false
    private var clipped = false

    /// Called on the main queue when playback runs past the end of the project.
    public var onFinished: (() -> Void)?

    public init() {
        ring = mw_ring_create(16_384)
        let format = AVAudioFormat(standardFormatWithSampleRate: AudioConstants.sampleRate, channels: 2)!
        let ring = self.ring
        source = AVAudioSourceNode(format: format) { _, time, count, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else { return noErr }
            mw_ring_read(ring, l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int32(count), time.pointee.mHostTime)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        let thread = Thread { [weak self] in
            while let self, self.renderStep() {}
        }
        thread.name = "app.mawja.render"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 1 << 20
        thread.start()
    }

    /// Must be called before releasing the engine; stops the render thread.
    public func shutdown() {
        condition.lock()
        quit = true
        condition.broadcast()
        condition.unlock()
        engine.stop()
    }

    deinit {
        engine.stop()
        mw_ring_destroy(ring)
    }

    // MARK: Control

    public func setPlan(_ plan: RenderPlan) {
        condition.lock()
        self.plan = plan
        if let renderer { renderer.update(plan) } else if pendingSeek == nil { pendingSeek = baseFrame }
        condition.broadcast()
        condition.unlock()
    }

    public func play(from frame: Int) throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        condition.lock()
        pendingSeek = max(0, frame)
        wantsPlay = true
        finished = false
        mw_ring_set_playing(ring, false)
        condition.broadcast()
        condition.unlock()
    }

    public func pause() {
        condition.lock()
        wantsPlay = false
        mw_ring_set_playing(ring, false)
        condition.unlock()
    }

    public func stopEngine() {
        pause()
        engine.stop()
    }

    /// Restarts the hardware after a route or configuration change.
    public func restartEngine() throws {
        engine.stop()
        engine.prepare()
        try engine.start()
    }

    public var isPlaying: Bool {
        condition.lock(); defer { condition.unlock() }
        return wantsPlay
    }

    /// Timeline frame currently leaving the renderer's ring.
    public var currentFrame: Int {
        condition.lock(); defer { condition.unlock() }
        if let pendingSeek { return pendingSeek }
        return baseFrame + max(0, Int(mw_ring_read_index(ring) - baseIndex))
    }

    /// Host time at which the first frame after `play` was handed to the hardware.
    public var startHostTime: UInt64? {
        let t = mw_ring_start_host_time(ring)
        return t == 0 ? nil : t
    }

    public func takeLevels() -> Levels {
        var v = Levels()
        mw_ring_take_levels(ring, &v.peakL, &v.peakR, &v.rmsL, &v.rmsR)
        condition.lock()
        v.clipped = clipped
        clipped = false
        condition.unlock()
        return v
    }

    // MARK: Render thread

    private var scratchL = FloatBuffer(block), scratchR = FloatBuffer(block)

    /// One iteration of the render loop. Returns false when the thread should end.
    private func renderStep() -> Bool {
        condition.lock()
        if quit { condition.unlock(); return false }
        guard let plan, wantsPlay || pendingSeek != nil else {
            // Wake up regularly so that a dropped engine is noticed through the weak reference.
            condition.wait(until: Date().addingTimeInterval(0.5))
            condition.unlock()
            return true
        }
        if let seek = pendingSeek {
            // Seeking renders a preroll; do it without holding the lock.
            let r = renderer ?? ProjectRenderer(plan: plan)
            renderer = r
            condition.unlock()
            r.seek(to: seek)
            condition.lock()
            if pendingSeek == seek {
                pendingSeek = nil
                mw_ring_request_flush(ring)
                baseFrame = seek
                baseIndex = mw_ring_write_index(ring)
            }
            condition.unlock()
            return true
        }
        guard let renderer else { condition.unlock(); return true }
        condition.unlock()

        let ended = renderer.position >= renderer.durationWithTail
        if ended {
            if mw_ring_available(ring) == 0 { finish() } else { startIfReady(force: true); usleep(5000) }
            return true
        }
        guard mw_ring_available(ring) < Self.target, mw_ring_free(ring) >= Self.block else {
            startIfReady(force: false)
            usleep(3000)
            return true
        }
        renderer.render(scratchL.p, scratchR.p, Self.block)
        mw_ring_write(ring, scratchL.p, scratchR.p, Int32(Self.block))
        if renderer.preLimiterPeak > 1 {
            condition.lock(); clipped = true; condition.unlock()
        }
        startIfReady(force: false)
        return true
    }

    private func startIfReady(force: Bool) {
        condition.lock()
        if wantsPlay, pendingSeek == nil, !mw_ring_is_playing(ring), force || mw_ring_available(ring) >= 3072 {
            mw_ring_set_playing(ring, true)
        }
        condition.unlock()
    }

    private func finish() {
        condition.lock()
        let notify = wantsPlay && !finished && pendingSeek == nil
        if notify { wantsPlay = false; finished = true; mw_ring_set_playing(ring, false) }
        condition.unlock()
        if notify { DispatchQueue.main.async { [weak self] in self?.onFinished?() } } else { usleep(5000) }
    }
}
#endif
