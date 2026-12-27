#if canImport(AVFoundation)
import AVFoundation
import MawjaCore

/// Records the current input to a headerless PCM file that is valid at any moment.
public final class AudioRecorder: @unchecked Sendable {
    public struct Take: Sendable {
        public var frames: Int
        public var channels: Int
        public var peaks: WaveformPeaks
        /// Host time of the first recorded sample.
        public var startHostTime: UInt64
    }

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var writer: PCMWriter?
    private var converter: AVAudioConverter?
    private var firstHostTime: UInt64 = 0
    private var level: Float = 0
    private var failure: Error?
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioConstants.sampleRate, channels: 1, interleaved: false)!

    public init() {}

    public var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return writer != nil }
    public var frames: Int { lock.lock(); defer { lock.unlock() }; return writer?.frames ?? 0 }
    /// Peak since the last call.
    public func takeLevel() -> Float { lock.lock(); defer { lock.unlock() }; let v = level; level = 0; return v }
    /// A disk error that happened while recording.
    public var error: Error? { lock.lock(); defer { lock.unlock() }; return failure }
    /// Peak pairs recorded so far, starting at `index`, for the live waveform.
    public func peaks(from index: Int) -> [Int8] {
        lock.lock(); defer { lock.unlock() }
        guard let p = writer?.peaks.pairs, index < p.count else { return [] }
        return Array(p[index...])
    }

    public func start(url: URL) throws {
        let w = try PCMWriter(url: url, channels: 1)
        lock.lock()
        writer = w; firstHostTime = 0; level = 0; failure = nil
        lock.unlock()
        do { try startInput() } catch {
            lock.lock(); writer = nil; lock.unlock()
            w.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// (Re)connects to the current input device. Also used when the route changes mid-take.
    public func startInput() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MawjaError.encoder("no input") }
        lock.lock()
        converter = AVAudioConverter(from: format, to: output)
        converter?.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        if format.channelCount > 1 { converter?.channelMap = [0] }
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, time in
            self?.append(buffer, time)
        }
        engine.prepare()
        try engine.start()
    }

    private func append(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {
        lock.lock(); defer { lock.unlock() }
        guard let writer, let converter, failure == nil else { return }
        if firstHostTime == 0, time.isHostTimeValid { firstHostTime = time.hostTime }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
        let n = Int(out.frameLength)
        level = max(level, Vec.peak(data, n))
        do { try writer.write(interleaved: data, frames: n) } catch { failure = error }
    }

    @discardableResult
    public func stop() -> Take? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); defer { lock.unlock() }
        guard let w = writer else { return nil }
        writer = nil
        converter = nil
        w.close()
        guard w.frames > 0 else { return nil }
        return Take(frames: w.frames, channels: w.channels, peaks: w.peaks.finish(), startHostTime: firstHostTime)
    }
}

public extension AVAudioTime {
    /// Signed distance in seconds between two host times.
    static func seconds(from a: UInt64, to b: UInt64) -> Double {
        b >= a ? seconds(forHostTime: b - a) : -seconds(forHostTime: a - b)
    }
}
#endif
