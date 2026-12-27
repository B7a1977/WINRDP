import Foundation

/// What the analysis found; shown to the user and used to choose the processing.
public struct VoiceReport: Equatable, Sendable {
    public var speechDB: Float = -100
    public var noiseDB: Float = -100
    public var lufs: Float?
    public var humHz: Float = 0
    /// Level of the 5-8 kHz band during its loudest speech moments.
    public var sibilanceDB: Float = -100
    /// Average speech spectrum in the analysis bands, dB relative to their mean.
    public var bandsDB: [Float] = []
    public var clippedSamples = 0
    public var snr: Float { speechDB - noiseDB }
}

public struct StudioEnhancement: Sendable {
    public var report: VoiceReport
    public var settings: VoiceSettings
}

/// One-tap enhancement: measures the recording, then derives a processing chain for it.
public enum StudioEnhancer {
    static let bandCenters: [Double] = [120, 220, 350, 550, 1000, 2000, 3500, 6000, 10_000]
    /// Balanced close-mic narration, dB relative to the mean of the bands.
    static let targetCurve: [Float] = [9, 10.5, 9, 7.5, 1, -4.5, -7, -11, -15]
    private static let fftSize = 4096

    public struct Source {
        public var reader: PCMReader
        public var range: Range<Int>
        public init(reader: PCMReader, range: Range<Int>) { self.reader = reader; self.range = range }
    }

    public static func analyze(_ sources: [Source], isCancelled: () -> Bool = { false }) throws -> VoiceReport {
        // Look at up to ~3 minutes spread over the material; longer files gain nothing from more.
        let n = fftSize
        let total = sources.reduce(0) { $0 + $1.range.count }
        guard total > n else { return VoiceReport() }
        let maxFrames = 180 * 48_000
        let stride = max(n / 2, Int(Double(total) / Double(maxFrames) * Double(n)))
        let fft = FFT(size: n)
        let re = FloatBuffer(n), im = FloatBuffer(n), l = FloatBuffer(n), r = FloatBuffer(n)
        let window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        var frames: [(level: Float, bands: [Float], sib: Float)] = []
        var clipped = 0
        let meter = LoudnessMeter()
        let edges = bandCenters.map { (Int($0 / 1.35 / 48_000 * Double(n)), Int($0 * 1.35 / 48_000 * Double(n))) }
        let norm = 1 / (Float(n) * Float(n) * 0.375 / 2) // Hann power, one-sided

        for s in sources {
            var p = s.range.lowerBound
            while p + n <= s.range.upperBound {
                if isCancelled() { throw MawjaError.cancelled }
                s.reader.read(p, n, l.p, r.p)
                meter.add(l.p, r.p, min(stride, n))
                var e: Float = 0
                for i in 0..<n {
                    if abs(l.p[i]) >= 0.999 || abs(r.p[i]) >= 0.999 { clipped += 1 }
                    let x = (l.p[i] + r.p[i]) * 0.5
                    e += x * x
                    re.p[i] = x * window[i]; im.p[i] = 0
                }
                fft.forward(re.p, im.p)
                func band(_ a: Int, _ b: Int) -> Float {
                    var sum: Float = 0
                    for k in max(1, a)...max(1, b) { sum += re.p[k] * re.p[k] + im.p[k] * im.p[k] }
                    return sum * norm
                }
                let level = 10 * log10f(e / Float(n) + 1e-10)
                frames.append((level, edges.map { band($0.0, $0.1) }, 10 * log10f(band(427, 683) + 1e-12)))
                p += stride
            }
        }
        guard !frames.isEmpty else { return VoiceReport() }
        var rep = VoiceReport()
        let sorted = frames.map(\.level).sorted()
        rep.noiseDB = SilenceDetector.percentile(sorted, 0.08)
        let loud = SilenceDetector.percentile(sorted, 0.9)
        let speech = frames.filter { $0.level > max(loud - 15, rep.noiseDB + 3) }
        rep.speechDB = speech.isEmpty ? loud : 10 * log10f(speech.map { powf(10, $0.level / 10) }.reduce(0, +) / Float(speech.count))
        rep.lufs = meter.integrated
        rep.clippedSamples = clipped
        rep.sibilanceDB = SilenceDetector.percentile(speech.map(\.sib).sorted(), 0.95)

        // Average speech spectrum with the noise spectrum subtracted.
        let quiet = frames.filter { $0.level <= rep.noiseDB + 2 }
        rep.bandsDB = bandCenters.indices.map { b in
            let sp = speech.map { $0.bands[b] }.reduce(0, +) / Float(max(speech.count, 1))
            let nz = quiet.map { $0.bands[b] }.reduce(0, +) / Float(max(quiet.count, 1))
            return 10 * log10f(max(sp - nz, sp * 0.05) + 1e-12)
        }
        let mean = rep.bandsDB.reduce(0, +) / Float(rep.bandsDB.count)
        rep.bandsDB = rep.bandsDB.map { $0 - mean }

        if rep.noiseDB > -80 { rep.humHz = try detectHum(sources, isCancelled: isCancelled) }
        return rep
    }

    /// Looks for steady, narrow lines at mains harmonics with 1.5 Hz resolution. The quietest
    /// windows are used, where speech harmonics cannot hide or imitate the hum.
    static func detectHum(_ sources: [Source], isCancelled: () -> Bool) throws -> Float {
        let n = 32_768
        let l = FloatBuffer(n), r = FloatBuffer(n), re = FloatBuffer(n), im = FloatBuffer(n)
        var windows: [(source: Int, start: Int, energy: Float)] = []
        let total = sources.reduce(0) { $0 + $1.range.count }
        let step = max(n / 2, total / 200)
        for (i, s) in sources.enumerated() {
            var p = s.range.lowerBound
            while p + n <= s.range.upperBound {
                if isCancelled() { throw MawjaError.cancelled }
                s.reader.read(p, n, l.p, r.p)
                let e = Vec.sumSquares(l.p, n) + Vec.sumSquares(r.p, n)
                if e > 1e-6 { windows.append((i, p, e)) }
                p += step
            }
        }
        guard !windows.isEmpty else { return 0 }
        windows.sort { $0.energy < $1.energy }
        let fft = FFT(size: n)
        let hz = Float(AudioConstants.sampleRate) / Float(n)
        let count = Int(280 / hz)
        var spectrum = [Float](repeating: 0, count: count)
        for w in windows.prefix(6) {
            sources[w.source].reader.read(w.start, n, l.p, r.p)
            for i in 0..<n {
                re.p[i] = (l.p[i] + r.p[i]) * (0.25 - 0.25 * cosf(2 * .pi * Float(i) / Float(n)))
                im.p[i] = 0
            }
            fft.forward(re.p, im.p)
            for k in 0..<count { spectrum[k] += (re.p[k] * re.p[k] + im.p[k] * im.p[k]) / w.energy }
        }
        func prominence(_ f: Float) -> Float {
            let k = Int((f / hz).rounded())
            let peak = spectrum[(k - 1)...(k + 1)].max()!
            let around = ((k - 9)...(k - 5)).map { spectrum[$0] } + ((k + 5)...(k + 9)).map { spectrum[$0] }
            return 10 * log10f((peak + 1e-12) / (around.sorted()[around.count / 2] + 1e-12))
        }
        func score(_ base: Float) -> Float { (1...4).reduce(0) { $0 + max(0, prominence(base * Float($1)) - 8) } }
        let f50 = score(50), f60 = score(60)
        guard max(f50, f60) > 10 else { return 0 }
        return f50 >= f60 ? 50 : 60
    }

    /// Noise reduction, high-pass, adaptive EQ, de-esser, compression, enhancement, limiting.
    /// The loudness step is added by `finish` once the chain can be measured.
    public static func settings(for r: VoiceReport) -> VoiceSettings {
        var s = VoiceSettings()
        guard r.speechDB > -70 else { return s }

        // Cleaner recordings get gentler noise reduction.
        let strength = clampf((42 - r.snr) / 30, 0, 1)
        s.noise.strength = strength < 0.08 ? 0 : 0.3 + strength * 0.6
        s.noise.humHz = r.humHz

        s.eq.highPassHz = r.bandsDB.first.map { $0 > 14 ? 90 : 75 } ?? 75
        // Halfway correction towards the target keeps the speaker's own character.
        let freq: [Float] = bandCenters.map(Float.init)
        for i in freq.indices where i < r.bandsDB.count {
            var g = (targetCurve[i] - r.bandsDB[i]) * 0.5
            // Boosting highs of a noisy recording mostly boosts noise.
            let limitUp: Float = freq[i] >= 6000 ? clampf((r.snr - 10) / 8, 0, 3) : 3.5
            g = clampf(g, -4.5, limitUp)
            if abs(g) < 0.5 { continue }
            let type: BandType = i == freq.count - 1 ? .highShelf : .peak
            s.eq.bands.append(EQBand(type, freq[i], (g * 10).rounded() / 10, q: type == .peak ? 1.1 : 0.7071))
        }
        if s.eq.bands.count > EQSettings.maxBands {
            s.eq.bands.sort { abs($0.gainDB) > abs($1.gainDB) }
            s.eq.bands.removeLast(s.eq.bands.count - EQSettings.maxBands)
            s.eq.bands.sort { $0.frequency < $1.frequency }
        }

        // Bring speech to a known level by targeting thresholds at it.
        s.deEsser = DeEsserSettings(enabled: true, thresholdDB: clampf(r.sibilanceDB - 5, -55, -20), rangeDB: 7)
        // The compressor detects peaks, which sit well above the RMS speech level.
        s.compressor = CompressorSettings(enabled: true, thresholdDB: clampf(r.speechDB + 2, -45, -12), ratio: 2.6,
                                          attackMS: 10, releaseMS: 120, kneeDB: 10)
        s.compressor.adaptive = false
        s.gate = GateSettings(enabled: r.snr > 18, thresholdDB: clampf(r.noiseDB + 10, -65, r.speechDB - 14), rangeDB: 8)
        s.character.saturation = 0.1
        s.output.limiter = LimiterSettings(enabled: true, ceilingDB: -1)
        return s
    }

    /// Runs the derived chain over the material and sets the output gain that reaches the target.
    public static func finish(_ settings: VoiceSettings, sources: [Source], targetLUFS: Float, isCancelled: () -> Bool = { false }) throws -> VoiceSettings {
        var s = settings
        // Two passes: limiting makes the relation between gain and loudness slightly nonlinear.
        for _ in 0..<2 {
            let meter = LoudnessMeter()
            let chain = VoiceChain()
            let n = AudioConstants.maxBlock
            let l = FloatBuffer(n), r = FloatBuffer(n)
            var budget = 60 * 48_000 // the first minute of speech is representative
            var skip = VoiceChain.latency
            for src in sources where budget > 0 {
                var p = src.range.lowerBound
                while p < src.range.upperBound, budget > 0 {
                    if isCancelled() { throw MawjaError.cancelled }
                    let m = min(n, src.range.upperBound - p)
                    src.reader.read(p, m, l.p, r.p)
                    chain.process(s, bypass: false, mono: src.reader.channels == 1, l.p, r.p, m)
                    if skip > 0 { skip -= m } else { meter.add(l.p, r.p, m) }
                    p += m; budget -= m
                }
            }
            guard let lufs = meter.integrated else { return s }
            s.output.gainDB = clampf(s.output.gainDB + targetLUFS - lufs, -24, 30)
        }
        return s
    }

    public static func enhance(_ sources: [Source], targetLUFS: Float = -16, isCancelled: () -> Bool = { false }) throws -> StudioEnhancement {
        let report = try analyze(sources, isCancelled: isCancelled)
        let base = settings(for: report)
        let done = report.speechDB > -70 ? try finish(base, sources: sources, targetLUFS: targetLUFS, isCancelled: isCancelled) : base
        return StudioEnhancement(report: report, settings: done)
    }
}
