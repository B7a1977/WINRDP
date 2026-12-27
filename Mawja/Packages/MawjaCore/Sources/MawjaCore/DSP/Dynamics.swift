import Foundation

/// Downward expander with hysteresis and hold.
final class NoiseGate {
    private var env: Float = 0, gain: Float = 1, hold = 0, open = true

    func reset() { env = 0; gain = 1; hold = 0; open = true }

    func process(_ s: GateSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.enabled, s.rangeDB > 0.05 || gain < 0.999 else { gain = 1; return }
        let openAt = dbToGain(s.thresholdDB), closeAt = dbToGain(s.thresholdDB - 4)
        let floorGain = dbToGain(-s.rangeDB)
        let envRelease = onePole(ms: 20)
        let attack = onePole(ms: max(s.attackMS, 0.1)), release = onePole(ms: max(s.releaseMS, 1))
        let holdSamples = Int(s.holdMS * 48)
        for i in 0..<n {
            let x = max(abs(l[i]), abs(r[i]))
            env = x > env ? x : env * envRelease + x * (1 - envRelease)
            if env > openAt { open = true; hold = holdSamples }
            else if env < closeAt {
                if hold > 0 { hold -= 1 } else { open = false }
            }
            let target = open ? 1 : floorGain
            let k = target > gain ? attack : release
            gain = target + (gain - target) * k
            l[i] *= gain; r[i] *= gain
        }
    }
}

/// Feed-forward soft-knee compressor working in the log domain.
/// "Adaptive" makes the threshold follow the speaker's long-term level and the release
/// lengthen under sustained compression, so quiet and loud recordings respond alike.
final class Compressor {
    private var reduction: Float = 0      // dB, >= 0
    private var slowReduction: Float = 0
    private var speechLevel: Float = -20  // dB, long-term
    private var makeup: Float = 0
    private(set) var meterReduction: Float = 0

    func reset() { reduction = 0; slowReduction = 0; speechLevel = -20; makeup = 0; meterReduction = 0 }

    /// Static gain reduction (dB, positive) of a soft-knee curve.
    @inline(__always) static func curve(_ level: Float, threshold: Float, ratio: Float, knee: Float) -> Float {
        let slope = 1 - 1 / max(ratio, 1)
        let over = level - threshold
        if knee > 0, abs(over) * 2 <= knee {
            let k = over + knee / 2
            return slope * k * k / (2 * knee)
        }
        return over > 0 ? slope * over : 0
    }

    static func autoMakeup(_ s: CompressorSettings) -> Float {
        // Restores half of the reduction a full-scale signal would receive.
        0.5 * curve(0, threshold: s.thresholdDB, ratio: s.ratio, knee: s.kneeDB)
    }

    func process(_ s: CompressorSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.enabled else { reduction = 0; makeup = 0; meterReduction = 0; return }
        let attack = onePole(ms: max(s.attackMS, 0.1)), release = onePole(ms: max(s.releaseMS, 5))
        let slowRelease = onePole(ms: max(s.releaseMS, 5) * 4)
        let slowTrack = onePole(ms: 400)
        let levelTrack = onePole(ms: 1500)
        let wantMakeup = s.autoMakeup ? Self.autoMakeup(s) + s.makeupDB : s.makeupDB
        var peakReduction: Float = 0
        for i in 0..<n {
            let level = gainToDB(max(abs(l[i]), abs(r[i])))
            var threshold = s.thresholdDB
            if s.adaptive {
                if level > -45 { speechLevel = level + (speechLevel - level) * levelTrack }
                // speechLevel averages instantaneous sample levels; -24 is typical for speech peaking near -6.
                threshold += clampf((speechLevel + 24) * 0.5, -8, 8)
            }
            let want = Self.curve(level, threshold: threshold, ratio: s.ratio, knee: s.kneeDB)
            if want > reduction {
                reduction = want + (reduction - want) * attack
            } else {
                var k = release
                if s.adaptive {
                    let sustained = clampf(slowReduction / 8, 0, 1)
                    k = release + (slowRelease - release) * sustained
                }
                reduction = want + (reduction - want) * k
            }
            slowReduction = reduction + (slowReduction - reduction) * slowTrack
            makeup += (wantMakeup - makeup) * 0.0005
            peakReduction = max(peakReduction, reduction)
            let g = dbToGain(makeup - reduction)
            l[i] *= g; r[i] *= g
        }
        meterReduction = peakReduction
    }
}

/// Dynamic band reduction: only the sibilant band is turned down, and only while it is hot.
final class DeEsser {
    private var bandL = Biquad(), bandR = Biquad(), hp = Biquad(), lp = Biquad()
    private var env: Float = 0
    private var low: Float = 0, high: Float = 0

    func reset() { bandL.reset(); bandR.reset(); hp.reset(); lp.reset(); env = 0 }

    func process(_ s: DeEsserSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.enabled, s.rangeDB > 0.05 else { return }
        if s.lowHz != low || s.highHz != high {
            low = s.lowHz; high = max(s.highHz, s.lowHz + 500)
            let center = Double((low * high).squareRoot())
            let c = BiquadCoefficients(.bandPass, frequency: center, gainDB: 0, q: center / Double(high - low), sampleRate: AudioConstants.sampleRate)
            bandL.c = c; bandR.c = c
            hp.c = .init(.highPass, frequency: Double(low), gainDB: 0, q: 0.7071, sampleRate: AudioConstants.sampleRate)
            lp.c = .init(.lowPass, frequency: Double(high), gainDB: 0, q: 0.7071, sampleRate: AudioConstants.sampleRate)
            high = s.highHz
        }
        let attack = onePole(ms: 1), release = onePole(ms: 40)
        for i in 0..<n {
            let side = abs(lp.tick(hp.tick((l[i] + r[i]) * 0.5)))
            env = side + (env - side) * (side > env ? attack : release)
            let over = gainToDB(env) - s.thresholdDB
            let bl = bandL.tick(l[i]), br = bandR.tick(r[i])
            guard over > -3 else { continue }
            let reduction = min(Compressor.curve(over, threshold: 0, ratio: 5, knee: 6), s.rangeDB)
            let g = dbToGain(-reduction) - 1
            l[i] += bl * g; r[i] += br * g
        }
    }
}

/// Slow automatic gain rider that evens out sentence-to-sentence level differences.
final class VolumeLeveler {
    private var energy: Float = 0, gainDB: Float = 0

    func reset() { energy = 0; gainDB = 0 }

    func process(_ s: LevelerSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.enabled else { gainDB = 0; energy = 0; return }
        var at = 0
        while at < n {
            let m = min(64, n - at)
            let e = max(Vec.sumSquares(l + at, m), Vec.sumSquares(r + at, m)) / Float(m)
            let k = onePole(ms: 300, rate: AudioConstants.sampleRate / Double(m))
            energy = e + (energy - e) * k
            let level = 10 * log10f(energy + 1e-10)
            // Hold the gain during pauses so background noise is not pulled up.
            if level > s.gateDB {
                let want = clampf(s.targetDB - level, -s.maxGainDB, s.maxGainDB)
                let step = 6 * Float(m) / Float(AudioConstants.sampleRate) // 6 dB per second
                gainDB += clampf(want - gainDB, -step * 2, step)
            }
            let g = dbToGain(gainDB)
            Vec.scale(l + at, g, m); Vec.scale(r + at, g, m)
            at += m
        }
    }
}

/// Look-ahead brickwall limiter. The gain curve is the sliding minimum of the required gain,
/// box-smoothed over the look-ahead, which guarantees the ceiling is never exceeded.
public final class Limiter {
    public static let latency = 240
    private static let window = latency + 1
    private let delayL = FloatBuffer(latency), delayR = FloatBuffer(latency)
    private var delayPos = 0
    private let box = FloatBuffer(latency)
    private var boxPos = 0, boxSum = Double(latency)
    // Monotonic queue for the sliding minimum.
    private let qValue = FloatBuffer(latency + 2)
    private let qIndex = UnsafeMutablePointer<Int>.allocate(capacity: latency + 2)
    private var qHead = 0, qCount = 0, index = 0
    private var held: Float = 1
    public private(set) var minGain: Float = 1

    public init() {
        qIndex.initialize(repeating: 0, count: Self.latency + 2)
        reset()
    }

    deinit { qIndex.deallocate() }

    public func reset() {
        delayL.clear(); delayR.clear(); delayPos = 0
        for i in 0..<Self.latency { box.p[i] = 1 }
        boxPos = 0; boxSum = Double(Self.latency)
        qHead = 0; qCount = 0; index = 0; held = 1; minGain = 1
    }

    /// When disabled the signal is only delayed, so latency never changes.
    public func process(enabled: Bool, ceilingDB: Float, releaseMS: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        let ceiling = dbToGain(ceilingDB)
        let release = 1 - onePole(ms: max(releaseMS, 5))
        let cap = Self.latency + 2
        minGain = 1
        for i in 0..<n {
            let peak = max(abs(l[i]), abs(r[i]))
            let need: Float = enabled && peak > ceiling ? ceiling / peak : 1
            while qCount > 0, qValue.p[(qHead + qCount - 1) % cap] >= need { qCount -= 1 }
            let tail = (qHead + qCount) % cap
            qValue.p[tail] = need; qIndex[tail] = index
            qCount += 1
            while qIndex[qHead] <= index - Self.window { qHead = (qHead + 1) % cap; qCount -= 1 }
            index += 1
            let lowest = qValue.p[qHead]
            held = lowest < held ? lowest : min(lowest, held + (1 - held) * release + 1e-7)
            boxSum += Double(held - box.p[boxPos])
            box.p[boxPos] = held
            boxPos += 1
            if boxPos == Self.latency {
                boxPos = 0
                // Re-sum periodically to cancel rounding drift.
                var s = 0.0
                for k in 0..<Self.latency { s += Double(box.p[k]) }
                boxSum = s
            }
            let g = min(1, Float(boxSum / Double(Self.latency)))
            minGain = min(minGain, g)
            let dl = delayL.p[delayPos], dr = delayR.p[delayPos]
            delayL.p[delayPos] = l[i]; delayR.p[delayPos] = r[i]
            delayPos += 1
            if delayPos == Self.latency { delayPos = 0 }
            l[i] = dl * g; r[i] = dr * g
        }
    }
}
