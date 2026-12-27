import Foundation

/// Asymmetric tanh saturation with unity small-signal gain.
struct Saturator {
    private var amount: Float = 0
    private var dcL = Biquad(.highPass, 12), dcR = Biquad(.highPass, 12)

    mutating func reset() { dcL.reset(); dcR.reset(); amount = 0 }

    mutating func process(_ target: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard target > 0.001 || amount > 0.001 else { amount = 0; return }
        let step = clampf(target - amount, -0.05, 0.05)
        amount += step
        let k = 0.05 + amount * 3.2
        let bias = 0.18 * amount
        let tb = tanhf(bias)
        let norm = 1 / (k * (1 - tb * tb))
        // Peaks are squashed by the curve; give back part of the lost loudness.
        let lift = 1 + amount * 0.35
        for i in 0..<n {
            l[i] = (tanhf(k * l[i] + bias) - tb) * norm * lift
            r[i] = (tanhf(k * r[i] + bias) - tb) * norm * lift
        }
        dcL.process(l, n); dcR.process(r, n)
    }
}

/// Classic robot voice: ring modulation into tuned comb resonators that impose a fixed pitch.
final class RobotVoice {
    private let buf = FloatBuffer(4800), buf2 = FloatBuffer(4800)
    private var pos = 0, phase: Float = 0, mix: Float = 0

    func reset() { buf.clear(); buf2.clear(); pos = 0; phase = 0; mix = 0 }

    func process(_ s: CharacterSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.robot > 0.001 || mix > 0.001 else { mix = 0; return }
        let rate = Float(AudioConstants.sampleRate)
        let hz = clampf(s.robotHz, 50, 400)
        let d1 = Int(rate / hz), d2 = Int(rate / (hz * 1.5))
        let inc = 2 * Float.pi * hz * 0.5 / rate
        let smooth = onePole(ms: 10)
        for i in 0..<n {
            mix = s.robot + (mix - s.robot) * smooth
            let x = (l[i] + r[i]) * 0.5
            phase += inc
            if phase > 2 * .pi { phase -= 2 * .pi }
            let carrier = sinf(phase)
            let ring = x * (0.45 + 0.9 * carrier)
            let a = ring + 0.78 * buf.p[(pos + 4800 - d1) % 4800]
            let b = ring + 0.62 * buf2.p[(pos + 4800 - d2) % 4800]
            buf.p[pos] = a; buf2.p[pos] = b
            pos += 1
            if pos == 4800 { pos = 0 }
            let wet = tanhf((a * 0.45 + b * 0.25) * 1.4) * 0.8
            l[i] += (wet - l[i]) * mix
            r[i] += (wet - r[i]) * mix
        }
    }
}

/// 8 kHz sample-and-hold with 8-bit mu-law companding, as in telephone networks.
struct LoFi {
    private var pre1 = Biquad(.lowPass, 3400, q: 0.5412), pre2 = Biquad(.lowPass, 3400, q: 1.3066)
    private var post1 = Biquad(.lowPass, 3600, q: 0.5412), post2 = Biquad(.lowPass, 3600, q: 1.3066)
    private var counter = 0, held: Float = 0, mix: Float = 0

    mutating func reset() { self = LoFi() }

    mutating func process(_ target: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard target > 0.001 || mix > 0.001 else { mix = 0; return }
        let mu: Float = 255, logMu = logf(1 + mu), smooth = onePole(ms: 10)
        for i in 0..<n {
            mix = target + (mix - target) * smooth
            let x = pre2.tick(pre1.tick((l[i] + r[i]) * 0.5))
            if counter == 0 {
                let c = clampf(x, -1, 1)
                let y = (c < 0 ? -1 : 1) * logf(1 + mu * abs(c)) / logMu
                let q = (y * 127).rounded() / 127
                held = (q < 0 ? -1 : 1) * (powf(1 + mu, abs(q)) - 1) / mu
            }
            counter = (counter + 1) % 6
            let wet = post2.tick(post1.tick(held))
            l[i] += (wet - l[i]) * mix
            r[i] += (wet - r[i]) * mix
        }
    }
}

/// Feedback delay with a darkening filter in the loop.
final class Echo {
    private static let size = 96_000
    private let bl = FloatBuffer(size), br = FloatBuffer(size)
    private var pos = 0, mix: Float = 0, delay: Float = 0, dl: Float = 0, dr: Float = 0
    private var dirty = false

    func reset() {
        if dirty { bl.clear(); br.clear() }
        dirty = false; pos = 0; mix = 0; delay = 0; dl = 0; dr = 0
    }

    func process(_ s: SpaceSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.echoMix > 0.001 || mix > 0.001 else { if dirty { reset() }; return }
        dirty = true
        let size = Self.size
        let want = clampf(s.echoMS * 48, 48, Float(size - 4))
        if delay == 0 { delay = want }
        let smooth = onePole(ms: 20), glide = onePole(ms: 120)
        let fb = clampf(s.echoFeedback, 0, 0.9)
        for i in 0..<n {
            mix = s.echoMix + (mix - s.echoMix) * smooth
            delay = want + (delay - want) * glide
            let d = Int(delay), f = delay - Float(d)
            let p0 = (pos - d + size) % size, p1 = (p0 - 1 + size) % size
            let el = bl.p[p0] * (1 - f) + bl.p[p1] * f
            let er = br.p[p0] * (1 - f) + br.p[p1] * f
            dl = el + (dl - el) * 0.35
            dr = er + (dr - er) * 0.35
            bl.p[pos] = l[i] + dl * fb
            br.p[pos] = r[i] + dr * fb
            pos += 1
            if pos == size { pos = 0 }
            l[i] += el * mix
            r[i] += er * mix
        }
    }
}

/// Eight-line feedback delay network with input diffusion.
final class Reverb {
    private static let lengths = [1423, 1637, 1873, 2069, 2311, 2543, 2801, 3109]
    private static let diffusion = [229, 347, 557, 787]
    private let lines = lengths.map { FloatBuffer($0) }
    private let aps = diffusion.map { FloatBuffer($0) }
    private let pre = FloatBuffer(1200)
    private var linePos = [Int](repeating: 0, count: 8)
    private var apPos = [Int](repeating: 0, count: 4)
    private var damp = [Float](repeating: 0, count: 8)
    private var prePos = 0, mix: Float = 0, dirty = false
    private var inputHP = Biquad(.highPass, 180)

    func reset() {
        if dirty { lines.forEach { $0.clear() }; aps.forEach { $0.clear() }; pre.clear() }
        for i in 0..<8 { damp[i] = 0 }
        inputHP.reset()
        dirty = false; mix = 0
    }

    func process(_ s: SpaceSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        guard s.reverbMix > 0.001 || mix > 0.001 else { if dirty { reset() }; return }
        dirty = true
        let t60 = 0.4 + s.reverbSize * s.reverbSize * 3.2
        let smooth = onePole(ms: 20)
        let dampK = 0.1 + s.reverbDamping * 0.7
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 16) { tmp in
            let g = tmp.baseAddress!, o = g + 8
            for k in 0..<8 { g[k] = powf(10, -3 * Float(Self.lengths[k]) / (t60 * 48_000)) }
            for i in 0..<n {
                mix = s.reverbMix + (mix - s.reverbMix) * smooth
                var x = pre.p[prePos]
                pre.p[prePos] = inputHP.tick((l[i] + r[i]) * 0.5)
                prePos += 1
                if prePos == pre.count { prePos = 0 }
                for k in 0..<4 {
                    let ap = aps[k]
                    let d = ap.p[apPos[k]]
                    let v = x - 0.62 * d
                    ap.p[apPos[k]] = v
                    x = d + 0.62 * v
                    apPos[k] += 1
                    if apPos[k] == ap.count { apPos[k] = 0 }
                }
                var sum: Float = 0
                for k in 0..<8 {
                    let v = lines[k].p[linePos[k]] * g[k]
                    damp[k] = v + (damp[k] - v) * dampK
                    o[k] = damp[k]
                    sum += o[k]
                }
                // Householder feedback matrix.
                sum *= 0.25
                for k in 0..<8 {
                    lines[k].p[linePos[k]] = x * 0.35 + o[k] - sum
                    linePos[k] += 1
                    if linePos[k] == lines[k].count { linePos[k] = 0 }
                }
                let wl = o[0] - o[2] + o[4] - o[6] + 0.5 * (o[1] + o[5])
                let wr = o[1] - o[3] + o[5] - o[7] + 0.5 * (o[0] + o[4])
                let dry = 1 - mix * 0.5
                l[i] = l[i] * dry + wl * mix
                r[i] = r[i] * dry + wr * mix
            }
        }
    }
}

/// Mono fold-down and mono-compatible widening (the added side signal cancels when summed).
final class StereoStage {
    private let buf = FloatBuffer(577)
    private var pos = 0, width: Float = 0, mono: Float = 0

    func reset() { buf.clear(); pos = 0; width = 0; mono = 0 }

    func process(_ s: OutputSettings, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        let wantMono: Float = s.channelMode == .mono ? 1 : 0
        let wantWidth = s.channelMode == .mono ? 0 : s.widen
        guard wantMono > 0 || wantWidth > 0.001 || mono > 0.001 || width > 0.001 else { mono = 0; width = 0; return }
        let smooth = onePole(ms: 10)
        for i in 0..<n {
            mono = wantMono + (mono - wantMono) * smooth
            width = wantWidth + (width - wantWidth) * smooth
            let m = (l[i] + r[i]) * 0.5
            let side = buf.p[pos] * width * 0.6
            buf.p[pos] = m
            pos += 1
            if pos == buf.count { pos = 0 }
            l[i] += (m - l[i]) * mono + side
            r[i] += (m - r[i]) * mono - side
        }
    }
}
