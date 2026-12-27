import Foundation

/// Windowed-sinc interpolation table for fractional reads.
enum Sinc {
    static let taps = 32, phases = 512

    /// Tables for a few cut-offs, so that pitching up does not alias.
    private static let cutoffs: [Double] = [1, 0.85, 0.7, 0.57, 0.46, 0.37, 0.3, 0.24]
    private static let tables: [FloatBuffer] = cutoffs.map(build)

    static func table(forRatio ratio: Double) -> UnsafePointer<Float> {
        let want = ratio <= 1.0001 ? 1 : 1 / ratio
        let i = cutoffs.firstIndex { $0 <= want + 1e-6 } ?? cutoffs.count - 1
        return UnsafePointer(tables[i].p)
    }

    static func build(cutoff: Double) -> FloatBuffer {
        let b = FloatBuffer((phases + 1) * taps)
        let beta = 8.0, half = Double(taps) / 2
        let fc = cutoff * 0.94
        for p in 0...phases {
            let frac = Double(p) / Double(phases)
            var sum = 0.0
            var row = [Double](repeating: 0, count: taps)
            for t in 0..<taps {
                let x = Double(t) - (half - 1) - frac
                let w = abs(x) >= half ? 0 : bessel(beta * sqrt(1 - (x / half) * (x / half))) / bessel(beta)
                let s = abs(x) < 1e-9 ? fc : sin(Double.pi * fc * x) / (Double.pi * x)
                row[t] = s * w
                sum += row[t]
            }
            for t in 0..<taps { b.p[p * taps + t] = Float(row[t] / sum) }
        }
        return b
    }

    static func bessel(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0, k = 1.0
        repeat {
            term *= (x / (2 * k)) * (x / (2 * k))
            sum += term
            k += 1
        } while term > sum * 1e-12
        return sum
    }

    /// `x` points at the sample for floor(position); taps span x[-15] ... x[16].
    @inline(__always)
    static func read(_ x: UnsafePointer<Float>, frac: Double, table: UnsafePointer<Float>) -> Float {
        let pf = frac * Double(phases)
        let p = Int(pf)
        let a = Float(pf - Double(p))
        let c0 = table + p * taps, c1 = c0 + taps
        let s = x - (taps / 2 - 1)
        var y0: Float = 0, y1: Float = 0
        for t in 0..<taps {
            y0 += s[t] * c0[t]
            y1 += s[t] * c1[t]
        }
        return y0 + (y1 - y0) * a
    }
}

/// Pull-model WSOLA time stretcher followed by a sinc resampler. Independent speed and pitch.
///
/// `speed` is source frames consumed per output frame, `pitch` the frequency ratio.
/// The source is read by absolute position, which suits both files and streaming history.
final class TimeStretcher {
    typealias Source = (_ position: Int, _ count: Int, _ l: FloatPtr, _ r: FloatPtr) -> Void

    private static let hop = 720                 // half a 30 ms segment
    private static let segment = hop * 2
    private static let search = 480              // +-10 ms covers voices down to 50 Hz
    private static let margin = Sinc.taps / 2 + 1

    private let zCapacity = 8192
    private let zL: FloatBuffer, zR: FloatBuffer  // stretched signal, overlap-added
    private var zStart = 0                        // absolute z index of zL[0]
    private var zReady = 0                        // absolute z index up to which output is complete
    private var zRead = 0.0
    private var srcRead = 0.0                     // source position matching zRead
    private var lastSegment: Int?
    private let window = FloatBuffer(segment)
    private let cL = FloatBuffer(segment + 2 * search), cR = FloatBuffer(segment + 2 * search)
    private let tmpl = FloatBuffer(hop), tR = FloatBuffer(hop), cand = FloatBuffer(segment + 2 * search)

    private(set) var speed = 1.0, pitch = 1.0

    init() {
        zL = FloatBuffer(zCapacity); zR = FloatBuffer(zCapacity)
        for i in 0..<Self.segment {
            window.p[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * (Double(i) + 0.5) / Double(Self.segment)))
        }
    }

    /// How far past the nominal source position the stretcher may read when speed is 1.
    static func lookahead(minPitch: Double) -> Int {
        Int(Double(hop) / minPitch) + hop + search + margin * 2 + 8
    }

    func set(speed: Double, pitch: Double) { self.speed = speed; self.pitch = pitch }

    func seek(to source: Double) {
        zL.clear(); zR.clear()
        zStart = -Self.hop
        zReady = -Self.hop
        zRead = 0
        srcRead = source
        lastSegment = nil
    }

    func process(_ outL: FloatPtr, _ outR: FloatPtr, _ n: Int, source: Source) {
        let table = Sinc.table(forRatio: pitch)
        for i in 0..<n {
            let zi = Int(zRead.rounded(.down))
            while zReady < zi + Self.margin + 1 { addSegment(source) }
            let at = zi - zStart
            if at >= Self.margin {
                let frac = zRead - Double(zi)
                outL[i] = Sinc.read(zL.p + at, frac: frac, table: table)
                outR[i] = Sinc.read(zR.p + at, frac: frac, table: table)
            } else {
                outL[i] = 0; outR[i] = 0
            }
            zRead += pitch
            srcRead += speed
        }
    }

    private func addSegment(_ source: Source) {
        let hop = Self.hop, seg = Self.segment, search = Self.search
        let tempo = speed / pitch
        // Compact the FIFO when the next segment would not fit.
        if zReady + seg - zStart > zCapacity {
            let keepFrom = max(zStart, min(Int(zRead) - Self.margin * 2, zReady))
            let shift = keepFrom - zStart, keep = zReady + hop - keepFrom
            memmove(zL.p, zL.p + shift, keep * 4)
            memmove(zR.p, zR.p + shift, keep * 4)
            zStart = keepFrom
        }
        let center = srcRead + (Double(zReady + hop) - zRead) * tempo
        var start = Int((center - Double(hop)).rounded())

        if let last = lastSegment {
            let natural = last + hop
            if abs(tempo - 1) < 1e-9, abs(natural - start) <= 2 {
                start = natural
            } else {
                source(natural, hop, tmpl.p, tR.p)
                for i in 0..<hop { tmpl.p[i] += tR.p[i] }
                let first = start - search
                source(first, seg + 2 * search, cL.p, cR.p)
                for i in 0..<(hop + 2 * search) { cand.p[i] = cL.p[i] + cR.p[i] }
                start = first + bestOffset()
                overlapAdd(cL.p + (start - first), cR.p + (start - first))
                lastSegment = start
                return
            }
        }
        source(start, seg, cL.p, cR.p)
        overlapAdd(cL.p, cR.p)
        lastSegment = start
    }

    private func overlapAdd(_ l: FloatPtr, _ r: FloatPtr) {
        let hop = Self.hop, at = zReady - zStart
        for i in 0..<hop {
            zL.p[at + i] += l[i] * window.p[i]
            zR.p[at + i] += r[i] * window.p[i]
        }
        for i in hop..<Self.segment {
            zL.p[at + i] = l[i] * window.p[i]
            zR.p[at + i] = r[i] * window.p[i]
        }
        zReady += hop
    }

    /// Normalized cross-correlation search: coarse pass on decimated data, then refinement.
    private func bestOffset() -> Int {
        let hop = Self.hop, range = 2 * Self.search
        func score(_ off: Int, _ step: Int) -> Float {
            var xy: Float = 0, yy: Float = 1e-9
            let c = cand.p + off
            var i = 0
            while i < hop {
                let y = c[i]
                xy += tmpl.p[i] * y
                yy += y * y
                i += step
            }
            return xy / yy.squareRoot()
        }
        // Slight preference for the nominal position keeps timing steady in silence and noise.
        func bias(_ off: Int) -> Float { 1 - 0.05 * abs(Float(off - Self.search)) / Float(Self.search) }
        var best = Self.search, bestScore = -Float.infinity
        var off = 0
        while off <= range {
            var v = score(off, 6)
            v = v > 0 ? v * bias(off) : v
            if v > bestScore { bestScore = v; best = off }
            off += 4
        }
        let around = best
        bestScore = -.infinity
        for o in max(0, around - 4)...min(range, around + 4) {
            let v = score(o, 1)
            if v > bestScore { bestScore = v; best = o }
        }
        return best
    }
}

/// Constant-latency streaming pitch shifter for the track chain.
final class PitchShifter {
    static let latency = 2816
    private static let size = 16_384, mask = size - 1
    private let hL = FloatBuffer(size), hR = FloatBuffer(size)
    private var written = 0
    private let stretcher = TimeStretcher()
    private var active = false, mix: Float = 0
    private let wL = FloatBuffer(AudioConstants.maxBlock), wR = FloatBuffer(AudioConstants.maxBlock)

    func reset() { hL.clear(); hR.clear(); written = 0; active = false; mix = 0 }

    func process(semitones: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        let mask = Self.mask
        for i in 0..<n {
            hL.p[(written + i) & mask] = l[i]
            hR.p[(written + i) & mask] = r[i]
        }
        let outStart = written - Self.latency
        written += n
        let want = abs(semitones) > 0.01
        if want && !active { stretcher.seek(to: Double(outStart)); active = true }
        if active {
            stretcher.set(speed: 1, pitch: pow(2, Double(clampf(semitones, -12, 12)) / 12))
            let hL = self.hL, hR = self.hR, limit = written
            stretcher.process(wL.p, wR.p, n) { pos, count, a, b in
                for i in 0..<count {
                    let k = pos + i
                    let ok = k >= 0 && k < limit && k > limit - Self.size
                    a[i] = ok ? hL.p[k & mask] : 0
                    b[i] = ok ? hR.p[k & mask] : 0
                }
            }
        }
        let smooth = onePole(ms: 8), target: Float = want ? 1 : 0
        for i in 0..<n {
            mix = target + (mix - target) * smooth
            let k = outStart + i
            let dl = k >= 0 ? hL.p[k & mask] : 0, dr = k >= 0 ? hR.p[k & mask] : 0
            if active {
                l[i] = dl + (wL.p[i] - dl) * mix
                r[i] = dr + (wR.p[i] - dr) * mix
            } else {
                l[i] = dl; r[i] = dr
            }
        }
        if !want && mix < 0.001 { active = false; mix = 0 }
    }
}
