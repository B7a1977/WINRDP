import Foundation
import XCTest
@testable import MawjaCore

struct SeededRandom {
    var state: UInt64
    init(_ s: UInt64) { state = s }
    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(state >> 40) / Float(1 << 24) * 2 - 1
    }
}

enum Signals {
    static let rate: Float = 48_000

    static func sine(_ hz: Float, _ seconds: Float, amp: Float = 0.5) -> [Float] {
        (0..<Int(seconds * rate)).map { amp * Float(sin(2 * Double.pi * Double(hz) * Double($0) / 48_000)) }
    }

    static func noise(_ seconds: Float, amp: Float, seed: UInt64 = 1) -> [Float] {
        var g = SeededRandom(seed)
        return (0..<Int(seconds * rate)).map { _ in amp * g.next() }
    }

    /// Glottal pulse train through formant resonators, with syllables and pauses.
    static func voice(_ seconds: Float, pitch: Float = 120, amp: Float = 0.3, pauses: Bool = true) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        var phase: Float = 0
        var f1 = Biquad(.bandPass, 600, q: 6), f2 = Biquad(.bandPass, 1300, q: 9), f3 = Biquad(.bandPass, 2600, q: 11)
        for i in 0..<n {
            let t = Float(i) / rate
            let f = pitch * (1 + 0.04 * sinf(2 * .pi * 3 * t))
            phase += f / rate
            if phase >= 1 { phase -= 1 }
            let pulse = phase < 0.4 ? sinf(.pi * phase / 0.4) - 0.6 : -0.6
            let v = f1.tick(pulse) + 0.6 * f2.tick(pulse) + 0.35 * f3.tick(pulse) + 0.1 * pulse
            // 4 syllables per second; pause during the last third of every 3 s.
            var env = 0.55 - 0.45 * cosf(2 * .pi * 4 * t)
            if pauses, t.truncatingRemainder(dividingBy: 3) > 2 { env = 0 }
            out[i] = v * env
        }
        var dc = Biquad(.highPass, 60)
        out = out.map { dc.tick($0) }
        let peak = out.map(abs).max()!
        return out.map { $0 * amp / peak }
    }

    static func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1))).squareRoot() }
    static func db(_ x: ArraySlice<Float>) -> Float { 20 * log10f(rms(x) + 1e-9) }

    /// Level of one frequency (Goertzel), as amplitude.
    static func tone(_ x: ArraySlice<Float>, _ hz: Float) -> Float {
        var c = 0.0, s = 0.0
        let w = 2 * Double.pi * Double(hz) / 48_000
        for (i, v) in x.enumerated() {
            let win = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(x.count))
            c += Double(v) * win * cos(w * Double(i)); s += Double(v) * win * sin(w * Double(i))
        }
        return Float(4 * (c * c + s * s).squareRoot() / Double(x.count))
    }

    /// Lag of `b` relative to `a` with the highest correlation.
    static func lag(_ a: [Float], _ b: [Float], max maxLag: Int, from: Int, count: Int) -> Int {
        var best = 0, score = -Float.infinity
        for d in 0...maxLag {
            var s: Float = 0
            for i in from..<(from + count) { s += a[i] * b[i + d] }
            if s > score { score = s; best = d }
        }
        return best
    }

    /// Amplitude envelope, for timing comparisons that must not lock onto the pitch period.
    static func envelope(_ x: [Float]) -> [Float] {
        var lp = Biquad(.lowPass, 25), e = x.map { lp.tick(abs($0)) }
        let mean = e.reduce(0, +) / Float(e.count)
        for i in e.indices { e[i] -= mean }
        return e
    }

    /// Fundamental by autocorrelation.
    static func pitch(_ x: ArraySlice<Float>, low: Float = 50, high: Float = 500) -> Float {
        let v = Array(x)
        let lo = Int(rate / high), hi = Int(rate / low)
        var c: [Float] = []
        for d in lo...hi {
            var s: Float = 0, e1: Float = 1e-9, e2: Float = 1e-9
            for i in 0..<(v.count - hi) { s += v[i] * v[i + d]; e1 += v[i] * v[i]; e2 += v[i + d] * v[i + d] }
            c.append(s / (e1 * e2).squareRoot())
        }
        // First local maximum close to the global one, to avoid octave errors.
        let top = c.max()!
        let best = lo + (1..<(c.count - 1)).first { c[$0] > top * 0.93 && c[$0] >= c[$0 - 1] && c[$0] >= c[$0 + 1] }!
        return rate / Float(best)
    }
}

/// Runs a chain over a mono signal; output is latency compensated.
func runChain(_ s: VoiceSettings, _ x: [Float], right: [Float]? = nil, bypass: Bool = false, block: Int = 512, tail: Int = 0) -> (l: [Float], r: [Float]) {
    let chain = VoiceChain()
    let pad = VoiceChain.latency + tail
    var l = x + [Float](repeating: 0, count: pad)
    var r = (right ?? x) + [Float](repeating: 0, count: pad)
    l.withUnsafeMutableBufferPointer { lb in
        r.withUnsafeMutableBufferPointer { rb in
            var at = 0
            while at < lb.count {
                let n = min(block, lb.count - at)
                chain.process(s, bypass: bypass, mono: right == nil, lb.baseAddress! + at, rb.baseAddress! + at, n)
                at += n
            }
        }
    }
    return (Array(l.dropFirst(VoiceChain.latency)), Array(r.dropFirst(VoiceChain.latency)))
}

final class TempFolder {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("mawja-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// Stores samples as an asset and returns it.
    func asset(_ x: [Float], right: [Float]? = nil, name: String = "a") -> AudioAsset {
        let id = UUID()
        let w = try! PCMWriter(url: pcm(id), channels: right == nil ? 1 : 2)
        if let right {
            try! w.write(interleaved: zip(x, right).flatMap { [$0, $1] }, frames: x.count)
        } else {
            try! w.write(interleaved: x, frames: x.count)
        }
        w.close()
        return AudioAsset(id: id, name: name, frames: x.count, channels: right == nil ? 1 : 2)
    }

    func pcm(_ id: UUID) -> URL { url.appendingPathComponent("\(id.uuidString).pcm") }
}

func render(_ plan: RenderPlan, from: Int = 0, count: Int, block: Int = 1000) -> (l: [Float], r: [Float]) {
    let r = ProjectRenderer(plan: plan)
    if from != 0 { r.seek(to: from) }
    var a = [Float](repeating: 0, count: count), b = a
    a.withUnsafeMutableBufferPointer { ab in
        b.withUnsafeMutableBufferPointer { bb in
            var at = 0
            while at < count {
                let n = min(block, count - at)
                r.render(ab.baseAddress! + at, bb.baseAddress! + at, n)
                at += n
            }
        }
    }
    return (a, b)
}
