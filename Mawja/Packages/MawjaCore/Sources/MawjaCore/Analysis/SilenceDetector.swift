import Foundation

public struct SilenceOptions: Equatable, Sendable {
    /// nil picks a threshold between the noise floor and the speech level automatically.
    public var thresholdDB: Float?
    public var minimumSilence: Double = 0.6
    /// Quiet time kept on each side of speech.
    public var padding: Double = 0.15
    public init(thresholdDB: Float? = nil, minimumSilence: Double = 0.6, padding: Double = 0.15) {
        self.thresholdDB = thresholdDB; self.minimumSilence = minimumSilence; self.padding = padding
    }
}

public enum SilenceDetector {
    static let hop = 480

    /// Level per 10 ms, in dB, after removing rumble that would mask pauses.
    static func levels(_ reader: PCMReader, _ range: Range<Int>, isCancelled: () -> Bool = { false }) throws -> [Float] {
        let l = FloatBuffer(hop), r = FloatBuffer(hop)
        var hpL = Biquad(.highPass, 90), hpR = Biquad(.highPass, 90)
        var out: [Float] = []
        out.reserveCapacity(range.count / hop + 1)
        var p = range.lowerBound
        while p < range.upperBound {
            if out.count % 1000 == 0, isCancelled() { throw MawjaError.cancelled }
            let n = min(hop, range.upperBound - p)
            reader.read(p, n, l.p, r.p)
            hpL.process(l.p, n); hpR.process(r.p, n)
            out.append(10 * log10f(max(Vec.sumSquares(l.p, n), Vec.sumSquares(r.p, n)) / Float(n) + 1e-10))
            p += n
        }
        return out
    }

    static func percentile(_ sorted: [Float], _ q: Float) -> Float {
        sorted.isEmpty ? -100 : sorted[min(sorted.count - 1, Int(Float(sorted.count) * q))]
    }

    /// Silent ranges in asset frames.
    public static func detect(_ reader: PCMReader, range: Range<Int>, options: SilenceOptions = .init(), isCancelled: () -> Bool = { false }) throws -> [Range<Int>] {
        let levels = try levels(reader, range, isCancelled: isCancelled)
        guard !levels.isEmpty else { return [] }
        let threshold: Float
        if let t = options.thresholdDB {
            threshold = t
        } else {
            let s = levels.sorted()
            let floor = max(percentile(s, 0.08), -75), speech = percentile(s, 0.9)
            // Nothing that looks like pauses: do not cut into continuous material.
            guard speech - floor > 10 else { return [] }
            threshold = min(floor + max(6, (speech - floor) * 0.3), speech - 12)
        }
        let pad = Int(options.padding * AudioConstants.sampleRate)
        let minimum = Int(options.minimumSilence * AudioConstants.sampleRate)
        var result: [Range<Int>] = []
        var runStart: Int?
        // Single loud 10 ms frames (clicks) do not end a pause; two in a row do.
        var loudRun = 0
        func close(_ start: Int, _ end: Int) {
            guard end - start >= minimum else { return }
            let a = start == range.lowerBound ? start : start + pad
            let b = end == range.upperBound ? end : end - pad
            if b - a >= hop { result.append(a..<b) }
        }
        for (i, v) in levels.enumerated() {
            let at = range.lowerBound + i * hop
            if v < threshold {
                if runStart == nil { runStart = at }
                loudRun = 0
            } else {
                loudRun += 1
                if loudRun == 2, let s = runStart { close(s, at - hop); runStart = nil }
            }
        }
        if let s = runStart { close(s, range.upperBound) }
        return result
    }
}
