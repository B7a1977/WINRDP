import Foundation

/// ITU-R BS.1770-4 gated integrated loudness for stereo at 48 kHz.
public final class LoudnessMeter {
    private var sL: Biquad, sR: Biquad, hL: Biquad, hR: Biquad
    private let hop = 4800 // 100 ms
    private var acc = 0.0, count = 0
    private var hops: [Float] = []
    public private(set) var peak: Float = 0
    private let a = FloatBuffer(AudioConstants.maxBlock), b = FloatBuffer(AudioConstants.maxBlock)

    public init() {
        let shelf = Biquad(.init(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285, a1: -1.69065929318241, a2: 0.73248077421585))
        let hp = Biquad(.init(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621))
        sL = shelf; sR = shelf; hL = hp; hR = hp
    }

    public func add(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        peak = max(peak, max(Vec.peak(l, n), Vec.peak(r, n)))
        var at = 0
        while at < n {
            let m = min(min(n - at, AudioConstants.maxBlock), hop - count)
            a.p.update(from: l + at, count: m); b.p.update(from: r + at, count: m)
            sL.process(a.p, m); hL.process(a.p, m)
            sR.process(b.p, m); hR.process(b.p, m)
            acc += Double(Vec.sumSquares(a.p, m) + Vec.sumSquares(b.p, m))
            count += m; at += m
            if count == hop { hops.append(Float(acc / Double(hop))); acc = 0; count = 0 }
        }
    }

    private static func lufs(_ e: Double) -> Double { -0.691 + 10 * log10(max(e, 1e-12)) }

    /// nil when there is no material above the absolute gate.
    public var integrated: Float? {
        var h = hops
        if h.count < 4 { // very short material: use what is there
            if count > 0 { h.append(Float(acc / Double(count))) }
            guard !h.isEmpty else { return nil }
            let v = Self.lufs(Double(h.reduce(0, +)) / Double(h.count))
            return v > -70 ? Float(v) : nil
        }
        let blocks: [Double] = (0...(h.count - 4)).map { i -> Double in
            let sum: Float = h[i] + h[i + 1] + h[i + 2] + h[i + 3]
            return Double(sum) / 4
        }
        let loud = blocks.filter { Self.lufs($0) > -70 }
        guard !loud.isEmpty else { return nil }
        let gate = Self.lufs(loud.reduce(0, +) / Double(loud.count)) - 10
        let kept = loud.filter { Self.lufs($0) > gate }
        guard !kept.isEmpty else { return nil }
        return Float(Self.lufs(kept.reduce(0, +) / Double(kept.count)))
    }
}

public enum LoudnessAnalysis {
    /// Loudness and peak of the whole mix, measured with the real renderer and no normalization.
    public static func measure(plan: RenderPlan, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> (lufs: Float?, peak: Float) {
        let r = ProjectRenderer(plan: plan)
        let meter = LoudnessMeter()
        let n = 4096
        let l = FloatBuffer(n), rr = FloatBuffer(n)
        var done = 0
        while done < plan.duration {
            if isCancelled() { throw MawjaError.cancelled }
            let m = min(n, plan.duration - done)
            r.render(l.p, rr.p, m)
            meter.add(l.p, rr.p, m)
            done += m
            progress(Double(done) / Double(plan.duration))
        }
        return (meter.integrated, meter.peak)
    }

    /// Correction for a target, limited so that it never becomes extreme.
    public static func normalizationGain(lufs: Float?, target: Float) -> Float {
        guard let lufs else { return 0 }
        return clampf(target - lufs, -30, 24)
    }
}
