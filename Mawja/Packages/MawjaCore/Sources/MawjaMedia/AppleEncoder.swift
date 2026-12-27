#if canImport(AVFoundation)
import AVFoundation
import MawjaCore

/// AAC (M4A) and FLAC through the system encoders.
public final class AppleEncoder: AudioFileSink {
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private let mono: Bool
    private var quantizer: Quantizer?

    /// Bitrates the system AAC encoder accepts for this configuration, in kbps.
    public static func aacBitrates(sampleRate: Int, mono: Bool) -> [Int] {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: mono ? 1 : 2),
              let aac = AVAudioFormat(settings: [
                  AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: mono ? 1 : 2,
              ]),
              let rates = AVAudioConverter(from: pcm, to: aac)?.applicableEncodeBitRates else { return [] }
        return rates.map { $0.intValue / 1000 }.filter { $0 > 0 }.sorted()
    }

    public init(url: URL, options: ExportOptions) throws {
        mono = options.mono
        let channels: AVAudioChannelCount = mono ? 1 : 2
        guard let f = AVAudioFormat(standardFormatWithSampleRate: Double(options.sampleRate), channels: channels) else { throw MawjaError.unsupportedFormat }
        format = f
        var settings: [String: Any] = [AVSampleRateKey: options.sampleRate, AVNumberOfChannelsKey: Int(channels)]
        switch options.format {
        case .m4a:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderAudioQualityKey] = AVAudioQuality.max.rawValue
            let allowed = Self.aacBitrates(sampleRate: options.sampleRate, mono: mono)
            let rate = allowed.last { $0 <= options.bitrateKbps } ?? allowed.first ?? options.bitrateKbps
            settings[AVEncoderBitRateKey] = rate * 1000
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVLinearPCMBitDepthKey] = options.bitDepth
            settings[AVEncoderBitDepthHintKey] = options.bitDepth
            if options.bitDepth == 16 { quantizer = Quantizer(bits: 16) }
        default:
            throw MawjaError.unsupportedFormat
        }
        do {
            file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw MawjaError.encoder(error.localizedDescription)
        }
    }

    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, frames: Int) throws {
        guard let file, frames > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let data = buffer.floatChannelData else {
            throw MawjaError.encoder("buffer")
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        if mono {
            for i in 0..<frames { data[0][i] = (l[i] + r[i]) * 0.5 }
        } else {
            data[0].update(from: l, count: frames)
            data[1].update(from: r, count: frames)
        }
        if quantizer != nil {
            for c in 0..<(mono ? 1 : 2) {
                for i in 0..<frames { data[c][i] = Float(quantizer!.quantize(data[c][i])) / 32768 }
            }
        }
        do { try file.write(from: buffer) } catch { throw MawjaError.encoder(error.localizedDescription) }
    }

    /// AVAudioFile finalises its container when it is released.
    public func finish() throws { file = nil }
}

public enum ExportService {
    /// Renders and encodes to `url`; removes partial output on failure or cancellation.
    public static func export(plan: RenderPlan, options: ExportOptions, title: String, to url: URL,
                              progress: @escaping (Double) -> Void, isCancelled: @escaping () -> Bool) throws {
        try? FileManager.default.removeItem(at: url)
        do {
            let sink: AudioFileSink
            switch options.format {
            case .wav: sink = try WAVWriter(url: url, sampleRate: options.sampleRate, bitDepth: options.bitDepth, mono: options.mono)
            case .mp3: sink = try MP3Writer(url: url, sampleRate: options.sampleRate, bitrateKbps: options.bitrateKbps, mono: options.mono, title: title)
            case .m4a, .flac: sink = try AppleEncoder(url: url, options: options)
            }
            try ProjectExporter.run(plan: plan, sampleRate: options.sampleRate, sink: sink, progress: progress, isCancelled: isCancelled)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
#endif
