import CRNNoise
import Foundation

/// RNNoise (recurrent neural network) followed by hiss suppression, with perceptual strength control.
/// Latency is constant, whether or not the network is running.
final class NoiseReducer {
    static let frame = 480
    /// One frame of buffering, RNNoise's own overlap-add delay and the hiss stage.
    static let latency = HissSuppressor.latency + 960

    private var states: [OpaquePointer]
    private let inL = FloatBuffer(frame), inR = FloatBuffer(frame)
    private let outL = FloatBuffer(frame), outR = FloatBuffer(frame)
    private let scratch = FloatBuffer(frame)
    private var fill = 0
    private let hiss = HissSuppressor()
    private let dry = StereoDelay(latency)
    private let dL = FloatBuffer(AudioConstants.maxBlock), dR = FloatBuffer(AudioConstants.maxBlock)
    private var residual: Float = 1      // share of the untouched signal left in the output
    private var vadGain: Float = 1, vadTarget: Float = 1, vadHold = 0
    private var warm = 0
    /// Most recent speech probability, for analysis.
    private(set) var speechProbability: Float = 0

    // Mains hum notches, 8 harmonics.
    private var hum: [Biquad] = []
    private var humHz: Float = 0

    init() { states = (0..<2).map { _ in rnnoise_create(nil) } }
    deinit { states.forEach { rnnoise_destroy($0) } }

    func reset() {
        resetNetwork()
        dry.reset()
        residual = 1
        for i in hum.indices { hum[i].reset() }
    }

    private func resetNetwork() {
        for s in states { rnnoise_init(s, nil) }
        inL.clear(); inR.clear(); outL.clear(); outR.clear()
        hiss.reset()
        fill = 0; vadGain = 1; vadTarget = 1; vadHold = 0; warm = 0
    }

    func process(_ s: NoiseReductionSettings, mono: Bool, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        processHum(s.humHz, l, r, n)
        dry.process(l, r, dL.p, dR.p, n)
        let strength = clampf(s.strength, 0, 1)
        // 0% leaves everything, 100% leaves nothing; in between is even in decibels.
        let target: Float = strength <= 0.001 ? 1 : (strength >= 0.999 ? 0 : dbToGain(-36 * strength))
        guard target < 1 || residual < 0.9999 else {
            if warm > 0 { resetNetwork() }
            residual = 1
            l.update(from: dL.p, count: n); r.update(from: dR.p, count: n)
            return
        }
        let vadSmoothUp = onePole(ms: 8), vadSmoothDown = onePole(ms: 90), smooth = onePole(ms: 8)
        for i in 0..<n {
            inL.p[fill] = l[i]; inR.p[fill] = r[i]
            l[i] = outL.p[fill]; r[i] = outR.p[fill]
            fill += 1
            if fill == Self.frame { runNetwork(isolation: s.isolation, mono: mono); fill = 0 }
        }
        hiss.process(strength: strength, l, r, n)
        for i in 0..<n {
            // Do not fade the network in before its pipeline is filled.
            let goal = warm < Self.latency ? 1 : target
            if warm < Self.latency { warm += 1 }
            residual = goal + (residual - goal) * smooth
            vadGain = vadTarget + (vadGain - vadTarget) * (vadTarget > vadGain ? vadSmoothUp : vadSmoothDown)
            l[i] = (l[i] + (dL.p[i] - l[i]) * residual) * vadGain
            r[i] = (r[i] + (dR.p[i] - r[i]) * residual) * vadGain
        }
    }

    private func runNetwork(isolation: Float, mono: Bool) {
        // RNNoise expects 16-bit scaled floats.
        for i in 0..<Self.frame { scratch.p[i] = inL.p[i] * 32768 }
        var vad = rnnoise_process_frame(states[0], outL.p, scratch.p)
        Vec.scale(outL.p, 1 / 32768, Self.frame)
        if mono {
            outR.p.update(from: outL.p, count: Self.frame)
        } else {
            for i in 0..<Self.frame { scratch.p[i] = inR.p[i] * 32768 }
            vad = max(vad, rnnoise_process_frame(states[1], outR.p, scratch.p))
            Vec.scale(outR.p, 1 / 32768, Self.frame)
        }
        speechProbability = vad
        if vad > 0.5 { vadHold = 20 } else if vadHold > 0 { vadHold -= 1 }
        vadTarget = vadHold > 0 ? 1 : 1 - clampf(isolation, 0, 1) * 0.97
    }

    private func processHum(_ hz: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        if hz != humHz {
            humHz = hz
            hum = hz < 20 ? [] : (1...8).flatMap { k -> [Biquad] in
                let b = Biquad(.notch, Double(hz) * Double(k), q: 18 + Double(k) * 4)
                return [b, b]
            }
        }
        for i in stride(from: 0, to: hum.count, by: 2) {
            hum[i].process(l, n)
            hum[i + 1].process(r, n)
        }
    }
}
