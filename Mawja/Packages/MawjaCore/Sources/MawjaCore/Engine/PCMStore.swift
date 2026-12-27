import Foundation

public enum MawjaError: LocalizedError, Equatable {
    case cannotOpen(String), cannotWrite(String), unsupportedFormat, noAudioTrack, cancelled, emptyProject
    case diskFull, encoder(String), microphoneDenied, corruptProject

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let n): return "Cannot open \(n)"
        case .cannotWrite(let n): return "Cannot write \(n)"
        case .unsupportedFormat: return "Unsupported format"
        case .noAudioTrack: return "The file has no audio track"
        case .cancelled: return "Cancelled"
        case .emptyProject: return "The project is empty"
        case .diskFull: return "Not enough storage"
        case .encoder(let m): return "Encoder error: \(m)"
        case .microphoneDenied: return "Microphone access denied"
        case .corruptProject: return "The project file is damaged"
        }
    }
}

/// Decoded audio lives on disk as headerless interleaved 32-bit float at 48 kHz. Having no header
/// means an interrupted recording is always valid up to its last written byte.
public final class PCMWriter {
    public let url: URL
    public let channels: Int
    public private(set) var frames = 0
    private let handle: FileHandle
    public private(set) var peaks: PeakBuilder

    public init(url: URL, channels: Int) throws {
        self.url = url
        self.channels = channels
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let h = try? FileHandle(forWritingTo: url) else { throw MawjaError.cannotWrite(url.lastPathComponent) }
        handle = h
        peaks = PeakBuilder(channels: channels)
    }

    public func write(interleaved p: UnsafePointer<Float>, frames n: Int) throws {
        guard n > 0 else { return }
        do {
            try handle.write(contentsOf: UnsafeRawBufferPointer(start: p, count: n * channels * 4))
        } catch {
            throw MawjaError.diskFull
        }
        peaks.add(p, frames: n)
        frames += n
    }

    public func close() { try? handle.close() }
}

/// Random access reader with a small window cache; never loads the file as a whole.
public final class PCMReader {
    public let channels: Int
    public let frames: Int
    private let fd: Int32
    private let cache: FloatBuffer
    private let cacheFrames = 16_384
    private var cacheStart = 0, cacheCount = 0

    public init(url: URL, channels: Int) throws {
        fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw MawjaError.cannotOpen(url.lastPathComponent) }
        self.channels = max(1, channels)
        frames = Int(lseek(fd, 0, SEEK_END)) / (4 * self.channels)
        cache = FloatBuffer(cacheFrames * self.channels)
    }

    deinit { close(fd) }

    private func load(around position: Int) {
        // Leave a little room behind for backwards-looking overlap reads.
        cacheStart = max(0, position - 2048)
        let bytes = cacheFrames * channels * 4
        var got = 0
        while got < bytes {
            let r = pread(fd, UnsafeMutableRawPointer(cache.p) + got, bytes - got, off_t(cacheStart * channels * 4 + got))
            if r <= 0 { break }
            got += r
        }
        cacheCount = got / (4 * channels)
    }

    /// Reads as stereo. Positions outside the file are silent.
    public func read(_ position: Int, _ count: Int, _ l: FloatPtr, _ r: FloatPtr) {
        var i = 0
        while i < count {
            let p = position + i
            if p < 0 || p >= frames {
                let run = p < 0 ? min(count - i, -p) : count - i
                (l + i).update(repeating: 0, count: run)
                (r + i).update(repeating: 0, count: run)
                i += run
                continue
            }
            if p < cacheStart || p >= cacheStart + cacheCount {
                load(around: p)
                if p >= cacheStart + cacheCount { // read error
                    (l + i).update(repeating: 0, count: count - i)
                    (r + i).update(repeating: 0, count: count - i)
                    return
                }
            }
            let run = min(count - i, cacheStart + cacheCount - p)
            let src = cache.p + (p - cacheStart) * channels
            if channels == 1 {
                (l + i).update(from: src, count: run)
                (r + i).update(from: src, count: run)
            } else {
                for k in 0..<run { l[i + k] = src[k * channels]; r[i + k] = src[k * channels + 1] }
            }
            i += run
        }
    }
}

/// Min/max overview of an asset with pre-computed zoom levels.
public final class WaveformPeaks: @unchecked Sendable {
    public static let base = 256
    static let factor = 4
    /// Each level holds interleaved (min, max) pairs in 1/127 steps.
    public let levels: [[Int8]]

    public init(base pairs: [Int8]) {
        var all = [pairs]
        while all.last!.count > 2 * 512 {
            let prev = all.last!
            let n = prev.count / 2
            var next = [Int8]()
            next.reserveCapacity(n / 2 + 2)
            var i = 0
            while i < n {
                var lo = Int8.max, hi = Int8.min
                for k in i..<min(i + Self.factor, n) { lo = min(lo, prev[2 * k]); hi = max(hi, prev[2 * k + 1]) }
                next.append(lo); next.append(hi)
                i += Self.factor
            }
            all.append(next)
        }
        levels = all
    }

    /// Peak range over a frame interval, using the coarsest level that still resolves it.
    public func range(_ from: Int, _ to: Int) -> (min: Float, max: Float) {
        let span = max(to - from, 1)
        var level = 0, unit = Self.base
        while level + 1 < levels.count, unit * Self.factor <= span { level += 1; unit *= Self.factor }
        let data = levels[level], n = data.count / 2
        let a = max(0, from / unit), b = min(n - 1, max(a, (to - 1) / unit))
        guard n > 0, a <= b else { return (0, 0) }
        var lo = Int8.max, hi = Int8.min
        for k in a...b { lo = min(lo, data[2 * k]); hi = max(hi, data[2 * k + 1]) }
        return (Float(lo) / 127, Float(hi) / 127)
    }

    public func save(to url: URL) throws {
        try levels[0].withUnsafeBytes { try Data($0).write(to: url, options: .atomic) }
    }

    public static func load(from url: URL) -> WaveformPeaks? {
        guard let d = try? Data(contentsOf: url), !d.isEmpty else { return nil }
        return WaveformPeaks(base: d.withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) })
    }

    /// Rebuilds the overview from PCM, chunk by chunk.
    public static func scan(url: URL, channels: Int) throws -> WaveformPeaks {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var b = PeakBuilder(channels: channels)
        let frameBytes = 4 * channels
        while let d = try h.read(upToCount: 65_536 * frameBytes), !d.isEmpty {
            d.withUnsafeBytes { raw in
                let n = raw.count / frameBytes
                if n > 0 { b.add(raw.bindMemory(to: Float.self).baseAddress!, frames: n) }
            }
        }
        return b.finish()
    }
}

public struct PeakBuilder {
    private let channels: Int
    public private(set) var pairs: [Int8] = []
    private var lo: Float = 0, hi: Float = 0, count = 0

    public init(channels: Int) { self.channels = channels }

    private static func quantize(_ x: Float) -> Int8 { Int8(max(-127, min(127, (x * 127).rounded()))) }

    public mutating func add(_ p: UnsafePointer<Float>, frames: Int) {
        for i in 0..<frames {
            for c in 0..<channels {
                let v = p[i * channels + c]
                if v.isNaN { continue }
                lo = min(lo, v); hi = max(hi, v)
            }
            count += 1
            if count == WaveformPeaks.base { flush() }
        }
    }

    private mutating func flush() {
        pairs.append(Self.quantize(lo)); pairs.append(Self.quantize(hi))
        lo = 0; hi = 0; count = 0
    }

    public func finish() -> WaveformPeaks {
        var copy = self
        if copy.count > 0 { copy.flush() }
        return WaveformPeaks(base: copy.pairs)
    }
}
