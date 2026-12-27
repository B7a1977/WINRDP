import CLame
import Foundation

public enum ExportFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case wav, m4a, mp3, flac
    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var isLossless: Bool { self == .wav || self == .flac }
    /// AAC-LC and MPEG-1 Layer III are not defined for 96 kHz.
    public var sampleRates: [Int] { isLossless ? [44_100, 48_000, 96_000] : [44_100, 48_000] }
}

public struct ExportOptions: Equatable, Codable, Sendable {
    public var format: ExportFormat = .m4a
    public var sampleRate = 48_000
    public var bitDepth = 24
    public var bitrateKbps = 256
    public var mono = false
    public init(format: ExportFormat = .m4a, sampleRate: Int = 48_000, bitDepth: Int = 24, bitrateKbps: Int = 256, mono: Bool = false) {
        self.format = format; self.sampleRate = sampleRate; self.bitDepth = bitDepth
        self.bitrateKbps = bitrateKbps; self.mono = mono
    }

    public func estimatedBytes(seconds: Double) -> Int {
        let channels = mono ? 1.0 : 2.0
        switch format {
        case .wav: return Int(seconds * Double(sampleRate * bitDepth / 8) * channels) + 44
        case .flac: return Int(seconds * Double(sampleRate * bitDepth / 8) * channels * 0.6)
        case .m4a, .mp3: return Int(seconds * Double(bitrateKbps) * 125)
        }
    }
}

/// Receives finished stereo audio at the export rate.
public protocol AudioFileSink: AnyObject {
    func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, frames: Int) throws
    func finish() throws
}

/// Float to integer conversion with TPDF dither for 16-bit output.
public struct Quantizer {
    private var seed: UInt32 = 0x9E37_79B9
    private let scale: Float
    private let dither: Bool

    public init(bits: Int) { scale = bits == 16 ? 32768 : 8_388_608; dither = bits == 16 }

    @inline(__always) private mutating func random() -> Float {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Float(seed >> 8) / 16_777_216
    }

    @inline(__always) public mutating func quantize(_ x: Float) -> Int32 {
        var v = x * scale
        if dither { v += random() - random() }
        return Int32(max(-scale, min(scale - 1, v.rounded())))
    }
}

/// Streaming WAV writer. Switches to RF64 automatically when the file passes 4 GB.
public final class WAVWriter: AudioFileSink {
    private let handle: FileHandle
    private let channels: Int, bits: Int, rate: Int
    private var dataBytes: UInt64 = 0
    private var quantizer: Quantizer
    private var buffer = Data()

    public init(url: URL, sampleRate: Int, bitDepth: Int, mono: Bool) throws {
        channels = mono ? 1 : 2
        bits = bitDepth == 16 ? 16 : 24
        rate = sampleRate
        quantizer = Quantizer(bits: bits)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let h = try? FileHandle(forWritingTo: url)
        else { throw MawjaError.cannotWrite(url.lastPathComponent) }
        handle = h
        try handle.write(contentsOf: header())
    }

    private func header() -> Data {
        var d = Data()
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let align = channels * bits / 8
        let padded = dataBytes + (dataBytes & 1)
        let riff = 4 + 36 + 24 + 8 + padded
        let big = riff > UInt64(UInt32.max)
        d.append(contentsOf: Array((big ? "RF64" : "RIFF").utf8)); u32(big ? .max : UInt32(riff))
        d.append(contentsOf: Array("WAVE".utf8))
        // Reserved space that becomes the ds64 chunk of an RF64 file.
        d.append(contentsOf: Array((big ? "ds64" : "JUNK").utf8)); u32(28)
        u64(big ? riff : 0); u64(big ? dataBytes : 0); u64(big ? dataBytes / UInt64(align) : 0); u32(0)
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(channels)
        u32(UInt32(rate)); u32(UInt32(rate * align)); u16(align); u16(bits)
        d.append(contentsOf: Array("data".utf8)); u32(big ? .max : UInt32(dataBytes))
        return d
    }

    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, frames: Int) throws {
        buffer.removeAll(keepingCapacity: true)
        for i in 0..<frames {
            for c in 0..<channels {
                let x = channels == 1 ? (l[i] + r[i]) * 0.5 : (c == 0 ? l[i] : r[i])
                let v = quantizer.quantize(x)
                buffer.append(UInt8(truncatingIfNeeded: v))
                buffer.append(UInt8(truncatingIfNeeded: v >> 8))
                if bits == 24 { buffer.append(UInt8(truncatingIfNeeded: v >> 16)) }
            }
        }
        do { try handle.write(contentsOf: buffer) } catch { throw MawjaError.diskFull }
        dataBytes += UInt64(buffer.count)
    }

    public func finish() throws {
        if dataBytes & 1 == 1 { try handle.write(contentsOf: Data([0])) }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header())
        try handle.close()
    }
}

/// LAME based constant bitrate MP3 encoder.
public final class MP3Writer: AudioFileSink {
    private let handle: FileHandle
    private let lame: lame_t
    private let mono: Bool
    private var out = [UInt8](repeating: 0, count: 65_536)
    private var mix: [Float] = []

    public init(url: URL, sampleRate: Int, bitrateKbps: Int, mono: Bool, title: String? = nil) throws {
        guard let g = lame_init() else { throw MawjaError.encoder("lame_init") }
        lame = g
        self.mono = mono
        lame_set_num_channels(g, mono ? 1 : 2)
        lame_set_mode(g, mono ? MONO : JOINT_STEREO)
        lame_set_in_samplerate(g, Int32(sampleRate))
        lame_set_out_samplerate(g, Int32(sampleRate))
        lame_set_brate(g, Int32(bitrateKbps))
        lame_set_quality(g, 2)
        lame_set_bWriteVbrTag(g, 1)
        if let title {
            id3tag_init(g)
            id3tag_v2_only(g)
            // LAME's Latin-1 API cannot hold Arabic; the UTF-16 call can.
            var utf16: [UInt16] = [0xFEFF] + Array(title.utf16) + [0]
            id3tag_set_textinfo_utf16(g, "TIT2", &utf16)
        }
        guard lame_init_params(g) >= 0 else { lame_close(g); throw MawjaError.encoder("lame_init_params") }
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let h = try? FileHandle(forUpdating: url)
        else { lame_close(g); throw MawjaError.cannotWrite(url.lastPathComponent) }
        handle = h
    }

    deinit { lame_close(lame) }

    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, frames: Int) throws {
        let need = frames * 5 / 4 + 7200
        if out.count < need { out = [UInt8](repeating: 0, count: need) }
        let n: Int32
        if mono {
            mix = (0..<frames).map { (l[$0] + r[$0]) * 0.5 }
            n = lame_encode_buffer_ieee_float(lame, mix, mix, Int32(frames), &out, Int32(out.count))
        } else {
            n = lame_encode_buffer_ieee_float(lame, l, r, Int32(frames), &out, Int32(out.count))
        }
        guard n >= 0 else { throw MawjaError.encoder("lame \(n)") }
        do { try handle.write(contentsOf: out[0..<Int(n)]) } catch { throw MawjaError.diskFull }
    }

    public func finish() throws {
        let n = lame_encode_flush(lame, &out, Int32(out.count))
        if n > 0 { try handle.write(contentsOf: out[0..<Int(n)]) }
        // Fill in the Xing/Info frame, which gives players exact duration and gapless trimming.
        let id3 = lame_get_id3v2_tag(lame, nil, 0)
        var tag = [UInt8](repeating: 0, count: 8192)
        let size = lame_get_lametag_frame(lame, &tag, tag.count)
        if size > 0, size <= tag.count {
            try handle.seek(toOffset: UInt64(id3))
            try handle.write(contentsOf: tag[0..<size])
        }
        try handle.close()
    }
}

public enum ProjectExporter {
    /// Renders the plan chunk by chunk into a sink.
    public static func run(plan: RenderPlan, sampleRate: Int, sink: AudioFileSink, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        let total = plan.durationWithTail
        guard total > 0 else { throw MawjaError.emptyProject }
        let renderer = ProjectRenderer(plan: plan)
        let chunk = 4096
        let l = FloatBuffer(chunk), r = FloatBuffer(chunk)
        let resampler = sampleRate == projectSampleRate ? nil : Resampler(outputRate: Double(sampleRate))
        var ol: [Float] = [], or: [Float] = []
        var done = 0
        while done < total {
            if isCancelled() { throw MawjaError.cancelled }
            let n = min(chunk, total - done)
            renderer.render(l.p, r.p, n)
            done += n
            if let resampler {
                resampler.process(l.p, r.p, n, flush: done == total, into: &ol, &or)
                if !ol.isEmpty { try sink.write(ol, or, frames: ol.count) }
            } else {
                try sink.write(l.p, r.p, frames: n)
            }
            progress(Double(done) / Double(total))
        }
        try sink.finish()
    }

    /// Renders selected clips of one track to a new asset file, without track or master effects.
    public static func bounce(clips: [Clip], assets: [AudioAsset], assetURL: (UUID) -> URL, to url: URL, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> (frames: Int, channels: Int, peaks: WaveformPeaks) {
        guard let first = clips.map(\.start).min(), let last = clips.map(\.end).max() else { throw MawjaError.emptyProject }
        var p = Project(name: "bounce")
        p.assets = assets
        p.tracks[0].clips = clips.map { var c = $0; c.start -= first; return c }
        var plan = RenderPlan(project: p, bypassEffects: true, assetURL: assetURL)
        plan.limitMaster = false
        let stereo = !plan.tracks[0].mono
        let writer = try PCMWriter(url: url, channels: stereo ? 2 : 1)
        defer { writer.close() }
        let renderer = ProjectRenderer(plan: plan)
        let chunk = 4096
        let l = FloatBuffer(chunk), r = FloatBuffer(chunk), mix = FloatBuffer(chunk * 2)
        var done = 0
        while done < last - first {
            if isCancelled() { throw MawjaError.cancelled }
            let n = min(chunk, last - first - done)
            renderer.render(l.p, r.p, n)
            if stereo {
                for i in 0..<n { mix.p[2 * i] = l.p[i]; mix.p[2 * i + 1] = r.p[i] }
                try writer.write(interleaved: mix.p, frames: n)
            } else {
                try writer.write(interleaved: l.p, frames: n)
            }
            done += n
            progress(Double(done) / Double(last - first))
        }
        return (writer.frames, writer.channels, writer.peaks.finish())
    }
}
