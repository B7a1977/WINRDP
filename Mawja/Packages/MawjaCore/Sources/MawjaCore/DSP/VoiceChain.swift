import Foundation

/// The complete per-track processing chain. One instance per track and renderer.
/// Latency never depends on the settings, so live tweaks cannot shift audio in time.
public final class VoiceChain {
    public static let latency = NoiseReducer.latency + PitchShifter.latency + FormantShifter.latency + Limiter.latency

    private let noise = NoiseReducer()
    private let pitch = PitchShifter()
    private let formant = FormantShifter()
    private let gate = NoiseGate()
    private let leveler = VolumeLeveler()
    private let highPass = SmoothFilter(.highPass, freq: 10, gain: 0, q: 0.7071)
    private let lowPass = [SmoothFilter(.lowPass, freq: 22_000, gain: 0, q: 0.5412),
                           SmoothFilter(.lowPass, freq: 22_000, gain: 0, q: 1.3066)]
    private var bands: [SmoothFilter] = []
    private let graphic = EQSettings.graphicFrequencies.map { SmoothFilter(.peak, freq: Double($0), gain: 0, q: 1.41) }
    private let bass = SmoothFilter(.lowShelf, freq: 120, gain: 0, q: 0.7071)
    private let treble = SmoothFilter(.highShelf, freq: 6000, gain: 0, q: 0.7071)
    private var highPassOn = false, lowPassOn = false
    private let deEsser = DeEsser()
    private let compressor = Compressor()
    private var saturator = Saturator()
    private let robot = RobotVoice()
    private var lofi = LoFi()
    private let echo = Echo()
    private let reverb = Reverb()
    private let stereo = StereoStage()
    private var outGain = GainRamp(1)
    private let limiter = Limiter()

    private let dry = StereoDelay(latency)
    private let dL = FloatBuffer(AudioConstants.maxBlock), dR = FloatBuffer(AudioConstants.maxBlock)
    private var bypassMix: Float = 0
    private var fresh = true

    public var gainReductionDB: Float { compressor.meterReduction }
    public var speechProbability: Float { noise.speechProbability }

    public init() {}

    public func reset() {
        noise.reset(); pitch.reset(); formant.reset(); gate.reset(); leveler.reset()
        deEsser.reset(); compressor.reset(); saturator.reset(); robot.reset(); lofi.reset()
        echo.reset(); reverb.reset(); stereo.reset(); limiter.reset(); dry.reset()
        fresh = true
    }

    /// In-place, `n` <= AudioConstants.maxBlock. `mono` promises that both channels are identical.
    public func process(_ s: VoiceSettings, bypass: Bool, mono: Bool, _ l: FloatPtr, _ r: FloatPtr, _ n: Int) {
        dry.process(l, r, dL.p, dR.p, n)
        configureFilters(s)

        noise.process(s.noise, mono: mono, l, r, n)
        gate.process(s.gate, l, r, n)
        pitch.process(semitones: s.pitch.semitones, l, r, n)
        var warp = s.pitch.formantSemitones
        if s.pitch.preserveFormants { warp -= s.pitch.semitones }
        formant.process(warp: powf(2, clampf(warp, -12, 12) / 12), l, r, n)
        if highPassOn { highPass.process(l, r, n) }
        leveler.process(s.leveler, l, r, n)
        for b in bands { b.process(l, r, n) }
        for g in graphic { g.process(l, r, n) }
        bass.process(l, r, n)
        treble.process(l, r, n)
        deEsser.process(s.deEsser, l, r, n)
        compressor.process(s.compressor, l, r, n)
        saturator.process(s.character.saturation, l, r, n)
        robot.process(s.character, l, r, n)
        lofi.process(s.character.lofi, l, r, n)
        if lowPassOn { for f in lowPass { f.process(l, r, n) } }
        echo.process(s.space, l, r, n)
        reverb.process(s.space, l, r, n)
        stereo.process(s.output, l, r, n)
        if fresh { outGain.snap(dbToGain(s.output.gainDB)) }
        outGain.apply(to: dbToGain(s.output.gainDB), l, r, n)
        limiter.process(enabled: s.output.limiter.enabled, ceilingDB: s.output.limiter.ceilingDB,
                        releaseMS: s.output.limiter.releaseMS, l, r, n)

        let target: Float = bypass ? 1 : 0
        if fresh { bypassMix = target }
        if target > 0 || bypassMix > 0.0005 {
            let k = onePole(ms: 8)
            for i in 0..<n {
                bypassMix = target + (bypassMix - target) * k
                l[i] += (dL.p[i] - l[i]) * bypassMix
                r[i] += (dR.p[i] - r[i]) * bypassMix
            }
        }
        fresh = false
    }

    private func configureFilters(_ s: VoiceSettings) {
        let eq = s.eq
        highPassOn = eq.highPassHz > 0
        if highPassOn { highPass.set(.highPass, freq: Double(eq.highPassHz), gain: 0, q: 0.7071) }
        lowPassOn = eq.lowPassHz > 0
        if lowPassOn {
            lowPass[0].set(.lowPass, freq: Double(eq.lowPassHz), gain: 0, q: 0.5412)
            lowPass[1].set(.lowPass, freq: Double(eq.lowPassHz), gain: 0, q: 1.3066)
        }
        while bands.count < eq.bands.count {
            let b = eq.bands[bands.count]
            bands.append(SmoothFilter(b.type, freq: Double(b.frequency), gain: 0, q: Double(b.q)))
        }
        if bands.count > eq.bands.count { bands.removeLast(bands.count - eq.bands.count) }
        for (f, b) in zip(bands, eq.bands) {
            f.set(b.type, freq: Double(b.frequency), gain: Double(b.gainDB), q: Double(b.q))
        }
        for (i, g) in graphic.enumerated() {
            g.set(.peak, freq: Double(EQSettings.graphicFrequencies[i]), gain: i < eq.graphic.count ? Double(eq.graphic[i]) : 0, q: 1.41)
        }
        bass.set(.lowShelf, freq: 120, gain: Double(eq.bassDB), q: 0.7071)
        treble.set(.highShelf, freq: 6000, gain: Double(eq.trebleDB), q: 0.7071)
        if fresh {
            highPass.snap(); lowPass.forEach { $0.snap() }; bands.forEach { $0.snap() }
            graphic.forEach { $0.snap() }; bass.snap(); treble.snap()
        }
    }
}
