import Foundation

/// Streaming stereo resampler from the 48 kHz engine rate to the export rate.
public final class Resampler {
    private let step: Double
    private let table: UnsafePointer<Float>
    private var bufL: [Float], bufR: [Float]
    private var position: Double
    private static let half = Sinc.taps / 2

    public init(outputRate: Double) {
        step = AudioConstants.sampleRate / outputRate
        table = Sinc.table(forRatio: step > 1 ? step : 1)
        // Zeros in front centre the filter on the first sample.
        bufL = Array(repeating: 0, count: Self.half); bufR = bufL
        position = Double(Self.half)
    }

    public func process(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int, flush: Bool = false, into outL: inout [Float], _ outR: inout [Float]) {
        bufL.append(contentsOf: UnsafeBufferPointer(start: l, count: n))
        bufR.append(contentsOf: UnsafeBufferPointer(start: r, count: n))
        if flush {
            bufL.append(contentsOf: repeatElement(0, count: Self.half + 1))
            bufR.append(contentsOf: repeatElement(0, count: Self.half + 1))
        }
        outL.removeAll(keepingCapacity: true); outR.removeAll(keepingCapacity: true)
        bufL.withUnsafeBufferPointer { bl in
            bufR.withUnsafeBufferPointer { br in
                while Int(position) + Self.half + 1 <= bl.count {
                    let i = Int(position), f = position - Double(i)
                    outL.append(Sinc.read(bl.baseAddress! + i, frac: f, table: table))
                    outR.append(Sinc.read(br.baseAddress! + i, frac: f, table: table))
                    position += step
                }
            }
        }
        let drop = min(max(0, Int(position) - Self.half), bufL.count)
        bufL.removeFirst(drop); bufR.removeFirst(drop)
        position -= Double(drop)
    }
}
