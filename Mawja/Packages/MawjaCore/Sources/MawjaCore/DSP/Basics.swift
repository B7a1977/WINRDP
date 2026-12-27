import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// The engine runs at one fixed internal rate. RNNoise is trained for exactly this rate.
public enum AudioConstants {
    public static let sampleRate: Double = 48_000
    public static let maxBlock = 512
}

public typealias FloatPtr = UnsafeMutablePointer<Float>

@inline(__always) public func dbToGain(_ db: Float) -> Float { powf(10, db * 0.05) }
@inline(__always) public func gainToDB(_ gain: Float) -> Float { 20 * log10f(max(gain, 1e-9)) }
@inline(__always) func clampf(_ x: Float, _ lo: Float, _ hi: Float) -> Float { min(max(x, lo), hi) }

/// One-pole coefficient reaching ~63% of a step in `ms` milliseconds.
@inline(__always) func onePole(ms: Float, rate: Double = AudioConstants.sampleRate) -> Float {
    ms <= 0 ? 0 : expf(-1 / (ms * 0.001 * Float(rate)))
}

/// Heap storage with a stable address, so the render thread never touches Array's CoW machinery.
public final class FloatBuffer {
    public let p: FloatPtr
    public let count: Int

    public init(_ count: Int) {
        self.count = count
        p = .allocate(capacity: max(count, 1))
        p.initialize(repeating: 0, count: max(count, 1))
    }

    deinit { p.deallocate() }

    public func clear() { p.update(repeating: 0, count: count) }
}

/// Vector helpers: Accelerate on Apple platforms, plain loops elsewhere (used by the Linux test run).
public enum Vec {
    @inline(__always) public static func peak(_ x: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        #if canImport(Accelerate)
        var r: Float = 0
        vDSP_maxmgv(x, 1, &r, vDSP_Length(n))
        return r
        #else
        var r: Float = 0
        for i in 0..<n { r = max(r, abs(x[i])) }
        return r
        #endif
    }

    @inline(__always) public static func sumSquares(_ x: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        #if canImport(Accelerate)
        var r: Float = 0
        vDSP_svesq(x, 1, &r, vDSP_Length(n))
        return r
        #else
        var r: Float = 0
        for i in 0..<n { r += x[i] * x[i] }
        return r
        #endif
    }

    @inline(__always) static func dot(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ n: Int) -> Float {
        #if canImport(Accelerate)
        var r: Float = 0
        vDSP_dotpr(a, 1, b, 1, &r, vDSP_Length(n))
        return r
        #else
        var r: Float = 0
        for i in 0..<n { r += a[i] * b[i] }
        return r
        #endif
    }

    @inline(__always) static func scale(_ x: FloatPtr, _ g: Float, _ n: Int) {
        #if canImport(Accelerate)
        var g = g
        vDSP_vsmul(x, 1, &g, x, 1, vDSP_Length(n))
        #else
        for i in 0..<n { x[i] *= g }
        #endif
    }

    @inline(__always) static func add(_ src: UnsafePointer<Float>, to dst: FloatPtr, _ n: Int) {
        #if canImport(Accelerate)
        vDSP_vadd(src, 1, dst, 1, dst, 1, vDSP_Length(n))
        #else
        for i in 0..<n { dst[i] += src[i] }
        #endif
    }
}

/// Linear ramp towards a target, spread over a block, to avoid zipper noise.
struct GainRamp {
    private(set) var current: Float
    init(_ value: Float) { current = value }

    mutating func snap(_ value: Float) { current = value }

    mutating func apply(to target: Float, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        if abs(target - current) < 1e-6 {
            current = target
            if target != 1 { Vec.scale(l, target, n); Vec.scale(r, target, n) }
            return
        }
        // Full scale change takes at least 10 ms.
        let maxStep = Float(n) / 480
        let end = current + clampf(target - current, -maxStep, maxStep)
        let inc = (end - current) / Float(n)
        var g = current
        for i in 0..<n { g += inc; l[i] *= g; r[i] *= g }
        current = end
    }
}

extension GainRamp {
    mutating func apply(to target: Float, _ x: FloatPtr, _ n: Int) {
        if abs(target - current) < 1e-6 {
            snap(target)
            if target != 1 { Vec.scale(x, target, n) }
            return
        }
        let maxStep = Float(n) / 480
        let end = current + clampf(target - current, -maxStep, maxStep)
        let inc = (end - current) / Float(n)
        var g = current
        for i in 0..<n { g += inc; x[i] *= g }
        snap(end)
    }
}

/// Fixed stereo delay.
final class StereoDelay {
    private let l: FloatBuffer, r: FloatBuffer
    private var pos = 0
    let length: Int

    init(_ length: Int) {
        self.length = length
        l = FloatBuffer(length)
        r = FloatBuffer(length)
    }

    func reset() { l.clear(); r.clear(); pos = 0 }

    func process(_ inL: UnsafePointer<Float>, _ inR: UnsafePointer<Float>, _ outL: FloatPtr, _ outR: FloatPtr, _ n: Int) {
        guard length > 0 else {
            if inL != UnsafePointer(outL) { outL.update(from: inL, count: n); outR.update(from: inR, count: n) }
            return
        }
        for i in 0..<n {
            let a = inL[i], b = inR[i]
            outL[i] = l.p[pos]; outR[i] = r.p[pos]
            l.p[pos] = a; r.p[pos] = b
            pos += 1
            if pos == length { pos = 0 }
        }
    }
}

/// In-place complex FFT used by the spectral processors. Power-of-two sizes only.
/// Conventions on every platform: forward unscaled, inverse scaled by 1/N.
public final class FFT {
    public let size: Int
    private let log2n: Int
    #if canImport(Accelerate)
    private let setup: FFTSetup
    #else
    private var cosT: [Float]
    private var sinT: [Float]
    #endif

    public init(size: Int) {
        precondition(size.nonzeroBitCount == 1)
        self.size = size
        log2n = size.trailingZeroBitCount
        #if canImport(Accelerate)
        setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2))!
        #else
        cosT = (0..<size / 2).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
        sinT = (0..<size / 2).map { Float(sin(2 * Double.pi * Double($0) / Double(size))) }
        #endif
    }

    #if canImport(Accelerate)
    deinit { vDSP_destroy_fftsetup(setup) }
    #endif

    public func forward(_ re: FloatPtr, _ im: FloatPtr) { run(re, im, inverse: false) }

    public func inverse(_ re: FloatPtr, _ im: FloatPtr) {
        run(re, im, inverse: true)
        Vec.scale(re, 1 / Float(size), size)
        Vec.scale(im, 1 / Float(size), size)
    }

    private func run(_ re: FloatPtr, _ im: FloatPtr, inverse: Bool) {
        #if canImport(Accelerate)
        var split = DSPSplitComplex(realp: re, imagp: im)
        vDSP_fft_zip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(inverse ? kFFTDirection_Inverse : kFFTDirection_Forward))
        #else
        let n = size
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j {
                swap(&re[i], &re[j])
                swap(&im[i], &im[j])
            }
        }
        let sign: Float = inverse ? 1 : -1
        cosT.withUnsafeBufferPointer { c in
            sinT.withUnsafeBufferPointer { s in
                var len = 2
                while len <= n {
                    let half = len / 2, step = n / len
                    var i = 0
                    while i < n {
                        for k in 0..<half {
                            let wr = c[k * step], wi = sign * s[k * step]
                            let a = i + k, b = a + half
                            let xr = re[b] * wr - im[b] * wi
                            let xi = re[b] * wi + im[b] * wr
                            re[b] = re[a] - xr; im[b] = im[a] - xi
                            re[a] += xr; im[a] += xi
                        }
                        i += len
                    }
                    len <<= 1
                }
            }
        }
        #endif
    }
}
