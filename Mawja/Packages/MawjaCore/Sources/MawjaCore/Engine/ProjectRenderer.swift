import Foundation

/// Immutable description of everything audible. Preview and export build it the same way and feed
/// it to the same renderer, which is what makes the exported file match what was heard.
public struct RenderPlan: Sendable {
    public struct TrackPlan: Sendable {
        var id: UUID
        var gain: Float, panL: Float, panR: Float
        var clips: [Clip]
        var settings: VoiceSettings
        var bypass: Bool
        var mono: Bool
        var tail: Int
    }

    public var tracks: [TrackPlan]
    public var masterGain: Float
    /// Off only for bouncing clips, where material must pass through bit-true.
    public var limitMaster = true
    public var assetURLs: [UUID: (url: URL, channels: Int)]
    public var duration: Int
    /// Duration plus the ring-out of echo and reverb.
    public var durationWithTail: Int

    public init(project: Project, bypassEffects: Bool = false, includeNormalization: Bool = true, assetURL: (UUID) -> URL) {
        let soloed = project.tracks.contains { $0.isSolo }
        var urls: [UUID: (url: URL, channels: Int)] = [:]
        for a in project.assets { urls[a.id] = (assetURL(a.id), a.channels) }
        assetURLs = urls
        tracks = project.tracks.compactMap { t in
            guard !t.clips.isEmpty, soloed ? t.isSolo : !t.isMuted else { return nil }
            let settings = t.effects.effective
            // Balance law: the centre position is unity gain.
            let l = t.pan <= 0 ? 1 : cosf(t.pan * .pi / 2), r = t.pan >= 0 ? 1 : cosf(t.pan * .pi / 2)
            return TrackPlan(
                id: t.id, gain: dbToGain(t.gainDB), panL: l, panR: r,
                clips: t.clips.sorted { $0.start < $1.start },
                settings: settings, bypass: bypassEffects || t.effects.bypassed,
                mono: t.clips.allSatisfy { urls[$0.assetID]?.channels == 1 },
                tail: Int(settings.tailSeconds * AudioConstants.sampleRate)
            )
        }
        let normalize = includeNormalization && project.master.normalize ? project.master.normalizeGainDB : 0
        masterGain = dbToGain(project.master.gainDB + normalize)
        duration = project.duration
        durationWithTail = max(duration, tracks.map { ($0.clips.last?.end ?? 0) + ($0.bypass ? 0 : $0.tail) }.max() ?? 0)
    }
}

/// Reads one clip, applying speed, pitch, gain and fades.
private final class ClipVoice {
    private let reader: PCMReader
    private var stretcher: TimeStretcher?
    private var expected: Int?          // next clip-relative output frame for the stretcher
    private var gain: GainRamp?
    private var signature: Clip?

    init(reader: PCMReader) { self.reader = reader }

    func render(_ clip: Clip, offset: Int, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        if clip.isPlain {
            reader.read(clip.sourceStart + offset, n, l, r)
        } else {
            let st = stretcher ?? TimeStretcher()
            stretcher = st
            let moved = signature.map { $0.sourceStart != clip.sourceStart || $0.speed != clip.speed || $0.pitchRatio != clip.pitchRatio } ?? true
            if expected != offset || moved { st.seek(to: Double(clip.sourceStart) + Double(offset) * clip.speed) }
            st.set(speed: clip.speed, pitch: clip.pitchRatio)
            st.process(l, r, n) { [reader] pos, count, a, b in reader.read(pos, count, a, b) }
            expected = offset + n
        }
        signature = clip

        let target = dbToGain(clip.gainDB)
        if gain == nil { gain = GainRamp(target) }
        gain!.apply(to: target, l, r, n)

        let fades = clip.fittedFades, length = clip.length
        if fades.in > 0, offset < fades.in {
            for i in 0..<min(n, fades.in - offset) {
                let g = Self.fade(Float(offset + i) / Float(fades.in))
                l[i] *= g; r[i] *= g
            }
        }
        let outStart = length - fades.out
        if fades.out > 0, offset + n > outStart {
            for i in max(0, outStart - offset)..<n {
                let g = Self.fade(Float(length - offset - i) / Float(fades.out))
                l[i] *= g; r[i] *= g
            }
        }
    }

    /// Smooth S-curve, no audible corners.
    @inline(__always) private static func fade(_ x: Float) -> Float {
        let c = clampf(x, 0, 1)
        return c * c * (3 - 2 * c)
    }
}

private final class TrackVoice {
    let chain = VoiceChain()
    var voices: [UUID: ClipVoice] = [:]
    var gainL = GainRamp(1), gainR = GainRamp(1)
    var fresh = true
}

/// Pull renderer: seek anywhere, then render consecutive blocks. Not thread safe by design; the
/// owner calls it from one thread and may hand over a new plan from any thread.
public final class ProjectRenderer {
    public static let latency = VoiceChain.latency + Limiter.latency
    /// Audio processed before the requested position so that gates, compressors and the
    /// noise model have settled when it becomes audible.
    static let preroll = 48_000

    private let lock = NSLock()
    private var pending: RenderPlan?
    private var plan: RenderPlan
    private var tracks: [UUID: TrackVoice] = [:]
    private var readers: [UUID: PCMReader] = [:]
    private let limiter = Limiter()
    private var masterGain: GainRamp
    private var inputPosition = 0
    private let tL = FloatBuffer(AudioConstants.maxBlock), tR = FloatBuffer(AudioConstants.maxBlock)
    private let cL = FloatBuffer(AudioConstants.maxBlock), cR = FloatBuffer(AudioConstants.maxBlock)
    private let sL = FloatBuffer(AudioConstants.maxBlock), sR = FloatBuffer(AudioConstants.maxBlock)

    /// Next timeline frame that `render` will return.
    public private(set) var position = 0
    /// Highest sample value of the mix before the safety limiter, since the last call.
    public private(set) var preLimiterPeak: Float = 0

    public init(plan: RenderPlan) {
        self.plan = plan
        masterGain = GainRamp(plan.masterGain)
        seek(to: 0)
    }

    public func update(_ plan: RenderPlan) {
        lock.lock(); pending = plan; lock.unlock()
    }

    public var durationWithTail: Int { lock.lock(); defer { lock.unlock() }; return (pending ?? plan).durationWithTail }

    private func takePending() {
        lock.lock()
        let p = pending
        pending = nil
        lock.unlock()
        guard let p else { return }
        plan = p
        let live = Set(p.tracks.map(\.id))
        tracks = tracks.filter { live.contains($0.key) }
        for t in p.tracks {
            let clips = Set(t.clips.map(\.id))
            if let v = tracks[t.id] { v.voices = v.voices.filter { clips.contains($0.key) } }
        }
        readers = readers.filter { p.assetURLs[$0.key] != nil }
    }

    public func seek(to frame: Int) {
        takePending()
        tracks.removeAll()
        limiter.reset()
        masterGain.snap(plan.masterGain)
        inputPosition = frame - Self.preroll
        var left = Self.preroll + Self.latency
        while left > 0 {
            let n = min(left, AudioConstants.maxBlock)
            step(sL.p, sR.p, n)
            left -= n
        }
        position = frame
        preLimiterPeak = 0
    }

    /// Renders any number of frames.
    public func render(_ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        takePending()
        preLimiterPeak = 0
        var at = 0
        while at < n {
            let m = min(n - at, AudioConstants.maxBlock)
            step(l + at, r + at, m)
            at += m
        }
        position += n
    }

    private func reader(_ id: UUID) -> PCMReader? {
        if let r = readers[id] { return r }
        guard let a = plan.assetURLs[id], let r = try? PCMReader(url: a.url, channels: a.channels) else { return nil }
        readers[id] = r
        return r
    }

    private func step(_ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        l.update(repeating: 0, count: n)
        r.update(repeating: 0, count: n)
        let from = inputPosition, to = from + n
        for t in plan.tracks {
            // Skip tracks that cannot be sounding here.
            let first = t.clips[0].start, last = t.clips[t.clips.count - 1].end
            guard to > first - Self.preroll, from < last + t.tail + Self.latency + 4800 else { continue }
            let v: TrackVoice
            if let existing = tracks[t.id] { v = existing } else { v = TrackVoice(); tracks[t.id] = v }
            tL.clear(); tR.clear()
            for clip in t.clips {
                if clip.start >= to { break }
                if clip.end <= from { continue }
                guard let source = reader(clip.assetID) else { continue }
                let voice: ClipVoice
                if let e = v.voices[clip.id] { voice = e } else { voice = ClipVoice(reader: source); v.voices[clip.id] = voice }
                let a = max(from, clip.start), b = min(to, clip.end)
                voice.render(clip, offset: a - clip.start, cL.p, cR.p, b - a)
                Vec.add(cL.p, to: tL.p + (a - from), b - a)
                Vec.add(cR.p, to: tR.p + (a - from), b - a)
            }
            v.chain.process(t.settings, bypass: t.bypass, mono: t.mono, tL.p, tR.p, n)
            let gl = t.gain * t.panL, gr = t.gain * t.panR
            if v.fresh { v.gainL.snap(gl); v.gainR.snap(gr); v.fresh = false }
            v.gainL.apply(to: gl, tL.p, n)
            v.gainR.apply(to: gr, tR.p, n)
            Vec.add(tL.p, to: l, n)
            Vec.add(tR.p, to: r, n)
        }
        masterGain.apply(to: plan.masterGain, l, r, n)
        preLimiterPeak = max(preLimiterPeak, max(Vec.peak(l, n), Vec.peak(r, n)))
        // Inaudible unless the mix would exceed the ceiling.
        limiter.process(enabled: plan.limitMaster, ceilingDB: -1, releaseMS: 80, l, r, n)
        inputPosition = to
    }
}
