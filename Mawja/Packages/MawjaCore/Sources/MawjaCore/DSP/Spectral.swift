import Foundation

/// Streaming stereo STFT with 75% overlap. Both real channels share one complex transform, so
/// any real, symmetric gain applied by `modify` acts on both channels alike. Latency = size.
final class StereoSTFT {
    let size: Int, hop: Int
    let re: FloatBuffer, im: FloatBuffer
    let fft: FFT
    private let window: FloatBuffer
    private let inL: FloatBuffer, inR: FloatBuffer, olaL: FloatBuffer, olaR: FloatBuffer
    private let outL: FloatBuffer, outR: FloatBuffer
    private var fill = 0

    init(size: Int) {
        self.size = size
        hop = size / 4
        fft = FFT(size: size)
        re = FloatBuffer(size); im = FloatBuffer(size); window = FloatBuffer(size)
        inL = FloatBuffer(size); inR = FloatBuffer(size); olaL = FloatBuffer(size); olaR = FloatBuffer(size)
        outL = FloatBuffer(hop); outR = FloatBuffer(hop)
        // sqrt-Hann for analysis and synthesis; at 75% overlap the squared windows sum to 2.
        for i in 0..<size { window.p[i] = Float(sin(Double.pi * (Double(i) + 0.5) / Double(size))) }
    }

    func reset() {
        for b in [inL, inR, olaL, olaR, outL, outR] { b.clear() }
        fill = 0
    }

    func process(_ l: FloatPtr, _ r: FloatPtr, _ n: Int, modify: () -> Void) {
        let tail = size - hop
        for i in 0..<n {
            let a = l[i], b = r[i]
            l[i] = outL.p[fill]; r[i] = outR.p[fill]
            inL.p[tail + fill] = a; inR.p[tail + fill] = b
            fill += 1
            if fill == hop { frame(modify); fill = 0 }
        }
    }

    private func frame(_ modify: () -> Void) {
        for i in 0..<size { re.p[i] = inL.p[i] * window.p[i]; im.p[i] = inR.p[i] * window.p[i] }
        fft.forward(re.p, im.p)
        modify()
        fft.inverse(re.p, im.p)
        for i in 0..<size {
            olaL.p[i] += re.p[i] * window.p[i] * 0.5
            olaR.p[i] += im.p[i] * window.p[i] * 0.5
        }
        outL.p.update(from: olaL.p, count: hop)
        outR.p.update(from: olaR.p, count: hop)
        for b in [olaL, olaR] {
            memmove(b.p, b.p + hop, (size - hop) * 4)
            (b.p + size - hop).update(repeating: 0, count: hop)
        }
        memmove(inL.p, inL.p + hop, (size - hop) * 4)
        memmove(inR.p, inR.p + hop, (size - hop) * 4)
    }

    /// Power of both channels in bin k.
    @inline(__always) func power(_ k: Int) -> Float {
        let m = (size - k) & (size - 1)
        return 0.5 * (re.p[k] * re.p[k] + im.p[k] * im.p[k] + re.p[m] * re.p[m] + im.p[m] * im.p[m])
    }

    @inline(__always) func applyGain(_ k: Int, _ g: Float) {
        re.p[k] *= g; im.p[k] *= g
        let m = size - k
        if k > 0, m != k { re.p[m] *= g; im.p[m] *= g }
    }
}

/// Stationary noise suppressor: minimum-statistics noise tracking and a decision-directed Wiener
/// gain. Runs behind RNNoise, whose network handles room and machine noise very well but lets
/// flat broadband hiss through.
final class HissSuppressor {
    static let latency = 1024
    private let stft = StereoSTFT(size: latency)
    private static let bins = latency / 2 + 1
    private static let subWindows = 8, subLength = 30     // 8 * 160 ms
    private let smooth = FloatBuffer(bins), noise = FloatBuffer(bins), prior = FloatBuffer(bins)
    private let current = FloatBuffer(bins), gain = FloatBuffer(bins)
    private let minima = FloatBuffer(bins * subWindows)
    private var frames = 0, sub = 0, inSub = 0

    init() { reset() }

    func reset() {
        stft.reset()
        smooth.clear(); prior.clear(); noise.clear()
        current.p.update(repeating: .infinity, count: current.count)
        minima.p.update(repeating: .infinity, count: minima.count)
        frames = 0; sub = 0; inSub = 0
    }

    /// `strength` 0...1 sets how deep stationary noise is pushed down.
    func process(strength: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        stft.process(l, r, n) { self.frame(strength) }
    }

    private func frame(_ strength: Float) {
        let bins = Self.bins
        var total: Float = 0
        for k in 0..<bins { total += stft.power(k) }
        // Digital silence says nothing about the room; keep the last estimate.
        guard total > 1e-6 else { return }
        for k in 0..<bins {
            let p = stft.power(k)
            smooth.p[k] = frames == 0 ? p : smooth.p[k] * 0.85 + p * 0.15
            current.p[k] = min(current.p[k], smooth.p[k])
        }
        frames += 1
        inSub += 1
        if inSub == Self.subLength {
            (minima.p + sub * bins).update(from: current.p, count: bins)
            current.p.update(from: smooth.p, count: bins)
            sub = (sub + 1) % Self.subWindows
            inSub = 0
        }
        // Trust in the estimate grows over the first second, so speech at the very start is safe.
        let trust = clampf((Float(frames) - 40) / 140, 0, 1)
        let floorGain = dbToGain(-(12 + 20 * strength) * trust)
        for k in 0..<bins {
            var m = current.p[k]
            for s in 0..<Self.subWindows { m = min(m, minima.p[s * bins + k]) }
            noise.p[k] = m * 2.2 // the minimum of a smoothed periodogram underestimates its mean
        }
        for k in 0..<bins {
            let nz = max(noise.p[k], 1e-12)
            let post = stft.power(k) / nz
            let xi = max(0.97 * prior.p[k] + 0.03 * max(post - 1, 0), 0.002)
            let g = max(xi / (1 + xi), floorGain)
            prior.p[k] = g * g * post
            gain.p[k] = g
        }
        for k in 0..<bins {
            // Light smoothing across frequency removes isolated "musical" bins.
            let a = gain.p[max(0, k - 1)], b = gain.p[min(bins - 1, k + 1)]
            stft.applyGain(k, 0.25 * a + 0.5 * gain.p[k] + 0.25 * b)
        }
    }
}

/// Moves the spectral envelope (vocal-tract resonances) without touching the pitch.
/// The envelope is estimated by cepstral smoothing.
final class FormantShifter {
    static let latency = 2048
    private let stft = StereoSTFT(size: latency)
    private let cr = FloatBuffer(latency), ci = FloatBuffer(latency)
    private let dry = StereoDelay(latency)
    private let dL = FloatBuffer(AudioConstants.maxBlock), dR = FloatBuffer(AudioConstants.maxBlock)
    private var mix: Float = 0, warm = 0, active = false

    func reset() { stft.reset(); dry.reset(); mix = 0; warm = 0; active = false }

    /// `warp` > 1 raises the formants.
    func process(warp: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        dry.process(l, r, dL.p, dR.p, n)
        let want = abs(warp - 1) > 0.002
        guard want || mix > 0.001 else {
            if active { stft.reset(); warm = 0; active = false }
            mix = 0
            l.update(from: dL.p, count: n); r.update(from: dR.p, count: n)
            return
        }
        active = true
        stft.process(l, r, n) { self.shift(warp) }
        let smooth = onePole(ms: 8)
        for i in 0..<n {
            let target: Float = want && warm >= 2 * Self.latency ? 1 : 0
            if warm < 2 * Self.latency { warm += 1 }
            mix = target + (mix - target) * smooth
            l[i] = dL.p[i] + (l[i] - dL.p[i]) * mix
            r[i] = dR.p[i] + (r[i] - dR.p[i]) * mix
        }
    }

    private func shift(_ warp: Float) {
        let n = Self.latency, half = n / 2
        for k in 0...half {
            let v = 0.5 * logf(stft.power(k) + 1e-9)
            cr.p[k] = v
            cr.p[(n - k) & (n - 1)] = v
        }
        ci.clear()
        stft.fft.inverse(cr.p, ci.p)
        // Keep quefrencies under 2 ms: a smooth envelope without pitch harmonics.
        let cut = 96
        for i in 1..<n {
            let q = min(i, n - i)
            cr.p[i] *= q >= cut ? 0 : 0.5 + 0.5 * cosf(Float.pi * Float(q) / Float(cut))
        }
        ci.clear()
        stft.fft.forward(cr.p, ci.p)
        for k in 0...half {
            let src = Float(k) / warp
            var shifted = cr.p[half]
            if src < Float(half) {
                let j = Int(src), f = src - Float(j)
                shifted = cr.p[j] * (1 - f) + cr.p[j + 1] * f
            }
            stft.applyGain(k, expf(clampf(shifted - cr.p[k], -2.3, 1.8)))
        }
    }
}
