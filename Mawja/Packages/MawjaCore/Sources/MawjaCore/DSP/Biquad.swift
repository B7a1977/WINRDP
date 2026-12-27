import Foundation

public enum BandType: String, Codable, CaseIterable, Sendable {
    case peak, lowShelf, highShelf, highPass, lowPass, bandPass, notch

    /// Types whose response is flat when the gain is 0 dB.
    var usesGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }
}

public struct BiquadCoefficients: Equatable, Sendable {
    public var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    public init() {}

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// RBJ audio EQ cookbook designs.
    public init(_ type: BandType, frequency: Double, gainDB: Double, q: Double, sampleRate: Double) {
        let f = min(max(frequency, 5), sampleRate * 0.49)
        let w = 2 * Double.pi * f / sampleRate
        let cw = cos(w), sw = sin(w)
        let alpha = sw / (2 * max(q, 0.05))
        let a = pow(10, gainDB / 40)
        let b0, b1, b2, a0, a1, a2: Double
        switch type {
        case .peak:
            b0 = 1 + alpha * a; b1 = -2 * cw; b2 = 1 - alpha * a
            a0 = 1 + alpha / a; a1 = -2 * cw; a2 = 1 - alpha / a
        case .lowShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) - (a - 1) * cw + s); b1 = 2 * a * ((a - 1) - (a + 1) * cw)
            b2 = a * ((a + 1) - (a - 1) * cw - s)
            a0 = (a + 1) + (a - 1) * cw + s; a1 = -2 * ((a - 1) + (a + 1) * cw)
            a2 = (a + 1) + (a - 1) * cw - s
        case .highShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) + (a - 1) * cw + s); b1 = -2 * a * ((a - 1) + (a + 1) * cw)
            b2 = a * ((a + 1) + (a - 1) * cw - s)
            a0 = (a + 1) - (a - 1) * cw + s; a1 = 2 * ((a - 1) - (a + 1) * cw)
            a2 = (a + 1) - (a - 1) * cw - s
        case .highPass:
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .lowPass:
            b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .bandPass:
            b0 = alpha; b1 = 0; b2 = -alpha
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .notch:
            b0 = 1; b1 = -2 * cw; b2 = 1
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        }
        self.init(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        return 10 * log10(max((nr * nr + ni * ni) / max(dr * dr + di * di, 1e-30), 1e-30))
    }
}

/// Plain transposed direct form II section, mono.
struct Biquad {
    var c: BiquadCoefficients
    private var z1 = 0.0, z2 = 0.0

    init(_ c: BiquadCoefficients = .init()) { self.c = c }

    init(_ type: BandType, _ f: Double, gain: Double = 0, q: Double = 0.7071, rate: Double = AudioConstants.sampleRate) {
        c = .init(type, frequency: f, gainDB: gain, q: q, sampleRate: rate)
    }

    mutating func reset() { z1 = 0; z2 = 0 }

    @inline(__always) mutating func tick(_ x: Float) -> Float {
        let xd = Double(x)
        let y = c.b0 * xd + z1
        z1 = c.b1 * xd - c.a1 * y + z2
        z2 = c.b2 * xd - c.a2 * y
        return Float(y)
    }

    mutating func process(_ x: FloatPtr, _ n: Int) {
        for i in 0..<n { x[i] = tick(x[i]) }
        // Flush denormals once per block.
        if abs(z1) < 1e-20 { z1 = 0 }
        if abs(z2) < 1e-20 { z2 = 0 }
    }
}

/// Stereo filter section whose parameters glide to new values, so sliders never click.
final class SmoothFilter {
    private(set) var type: BandType
    private var freq: Double, gain: Double, q: Double
    private var tFreq: Double, tGain: Double, tQ: Double
    private var l: Biquad, r: Biquad
    private var settled = true

    init(_ type: BandType, freq: Double, gain: Double, q: Double) {
        self.type = type
        self.freq = freq; self.gain = gain; self.q = q
        tFreq = freq; tGain = gain; tQ = q
        l = Biquad(type, freq, gain: gain, q: q)
        r = l
    }

    func set(_ type: BandType, freq: Double, gain: Double, q: Double) {
        if type != self.type {
            self.type = type
            self.freq = freq; self.gain = type.usesGain ? 0 : gain; self.q = q
            settled = false
        }
        guard freq != tFreq || gain != tGain || q != tQ || !settled else { return }
        tFreq = freq; tGain = gain; tQ = q
        settled = false
    }

    func snap() {
        freq = tFreq; gain = tGain; q = tQ
        updateCoefficients()
        settled = true
        l.reset(); r.reset()
    }

    private func updateCoefficients() {
        let c = BiquadCoefficients(type, frequency: freq, gainDB: gain, q: q, sampleRate: AudioConstants.sampleRate)
        l.c = c; r.c = c
    }

    /// True when processing would not change the signal.
    var isTransparent: Bool { settled && type.usesGain && abs(gain) < 0.001 }

    func process(_ x: FloatPtr, _ y: FloatPtr, _ n: Int) {
        if isTransparent { return }
        var at = 0
        while at < n {
            let m = settled ? n - at : min(64, n - at)
            if !settled {
                let k = 0.15
                freq *= pow(tFreq / freq, k)
                gain += (tGain - gain) * k
                q += (tQ - q) * k
                if abs(tFreq / freq - 1) < 1e-3, abs(tGain - gain) < 0.01, abs(tQ - q) < 0.005 {
                    freq = tFreq; gain = tGain; q = tQ
                    settled = true
                }
                updateCoefficients()
            }
            l.process(x + at, m)
            r.process(y + at, m)
            at += m
        }
    }
}
