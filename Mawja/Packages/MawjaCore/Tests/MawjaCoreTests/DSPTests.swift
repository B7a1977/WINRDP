import XCTest
@testable import MawjaCore

final class DSPTests: XCTestCase {
    func testFFTRoundTripAndPeak() {
        let n = 1024, fft = FFT(size: n)
        let re = FloatBuffer(n), im = FloatBuffer(n)
        for i in 0..<n { re.p[i] = cosf(2 * .pi * 32 * Float(i) / Float(n)); im.p[i] = 0 }
        let original = Array(UnsafeBufferPointer(start: re.p, count: n))
        fft.forward(re.p, im.p)
        XCTAssertEqual(re.p[32], Float(n) / 2, accuracy: 0.1)
        XCTAssertEqual(re.p[33], 0, accuracy: 0.1)
        fft.inverse(re.p, im.p)
        for i in 0..<n { XCTAssertEqual(re.p[i], original[i], accuracy: 1e-4) }
    }

    func testNeutralChainIsBitTransparent() {
        let x = Signals.voice(2)
        let y = runChain(VoiceSettings(), x)
        for i in stride(from: 0, to: x.count, by: 7) { XCTAssertEqual(y.l[i], x[i], accuracy: 1e-6) }
    }

    func testChainLatencyIsConstantForEveryPreset() {
        let x = Signals.voice(3, pauses: false)
        for p in VoicePreset.builtIn where !["robot", "echo", "reverb"].contains(p.id) {
            let y = runChain(p.settings, x, tail: 4000)
            // Compare with a zero reference shifted by 1500 so that early output would show, too.
            let padded = Signals.envelope([Float](repeating: 0, count: 1500) + y.l)
            let lag = Signals.lag(Signals.envelope(x), padded, max: 3000, from: 60_000, count: 48_000) - 1500
            // Compression reshapes the envelope a little; 17 ms is still well under audible sync error.
            XCTAssertLessThan(abs(lag), 800, p.id)
        }
    }

    func testEveryPresetChangesTheSignalAndRespectsCeiling() {
        let x = Signals.voice(3, amp: 0.9)
        for p in VoicePreset.builtIn where p.id != "original" {
            let y = runChain(p.settings, x)
            let diff = zip(x, y.l).map { $0 - $1 }
            XCTAssertGreaterThan(Signals.db(diff[...]) - Signals.db(x[...]), -30, "\(p.id) does nothing")
            XCTAssertLessThanOrEqual(y.l.map(abs).max()!, dbToGain(-1) + 1e-4, p.id)
            XCTAssertFalse(y.l.contains { !$0.isFinite }, p.id)
            XCTAssertGreaterThan(Signals.db(y.l[...]), -45, "\(p.id) is silent")
        }
    }

    func testPresetIDsAreUnique() {
        XCTAssertEqual(VoicePreset.builtIn.count, 17)
        XCTAssertEqual(Set(VoicePreset.builtIn.map(\.id)).count, 17)
    }

    func testDeepVoiceMatchesTheBrief() {
        let s = VoicePreset.deepVoice.settings
        XCTAssertEqual(s.eq.highPassHz, 70)
        let bands = s.eq.bands.map { ($0.type, $0.frequency, $0.gainDB) }
        let want: [(BandType, Float, Float)] = [(.lowShelf, 110, 4), (.peak, 180, 2), (.peak, 350, -3), (.peak, 3500, 3), (.highShelf, 10_000, 2)]
        for (b, w) in zip(bands, want) { XCTAssertTrue(b == w) }
        XCTAssertEqual(s.compressor.thresholdDB, -20); XCTAssertEqual(s.compressor.ratio, 3)
        XCTAssertEqual(s.compressor.attackMS, 10); XCTAssertEqual(s.compressor.releaseMS, 100)
        XCTAssertTrue(s.compressor.autoMakeup); XCTAssertGreaterThan(s.compressor.kneeDB, 0)
        XCTAssertEqual(s.output.limiter.ceilingDB, -1); XCTAssertTrue(s.output.limiter.enabled)
        XCTAssertTrue(s.gate.enabled); XCTAssertTrue(s.deEsser.enabled)
        XCTAssertEqual(s.deEsser.lowHz, 5000); XCTAssertEqual(s.deEsser.highHz, 8000)
        XCTAssertGreaterThan(s.character.saturation, 0)
    }

    func testIntensityZeroIsNeutral() {
        let x = Signals.voice(2, amp: 0.4)
        let y = runChain(VoicePreset.deepVoice.settings.scaled(by: 0), x)
        let diff = zip(x, y.l).map { $0 - $1 }
        XCTAssertLessThan(Signals.db(diff[...]) - Signals.db(x[...]), -20)
    }

    func testFiltersMatchTheirCurve() {
        var s = VoiceSettings()
        s.eq = VoicePreset.deepVoice.settings.eq
        s.eq.graphic[5] = 5
        for f: Float in [40, 110, 350, 1000, 3500, 12_000] {
            let x = Signals.sine(f, 1, amp: 0.1)
            let y = runChain(s, x).l
            let measured = 20 * log10f(Signals.tone(y[24_000...], f) / Signals.tone(x[24_000...], f))
            XCTAssertEqual(measured, Float(s.eq.responseDB(at: Double(f))), accuracy: 0.3, "\(f) Hz")
        }
    }

    func testLimiterNeverExceedsCeiling() {
        var x = Signals.noise(1, amp: 1.5)
        x[5000] = 8; x[20_000] = -5
        var s = VoiceSettings()
        s.output.limiter = LimiterSettings(enabled: true, ceilingDB: -1)
        let y = runChain(s, x).l
        XCTAssertLessThanOrEqual(y.map(abs).max()!, dbToGain(-1) + 1e-5)
        XCTAssertGreaterThan(Signals.db(y[...]), -20)
    }

    func testCompressorRatio() {
        var s = VoiceSettings()
        s.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3, kneeDB: 0)
        s.compressor.autoMakeup = false; s.compressor.adaptive = false
        let quiet = runChain(s, Signals.sine(1000, 1, amp: dbToGain(-14))).l
        let loud = runChain(s, Signals.sine(1000, 1, amp: dbToGain(-2))).l
        let change = Signals.db(loud[30_000...]) - Signals.db(quiet[30_000...])
        XCTAssertEqual(change, 4, accuracy: 0.8) // 12 dB in, 12 / 3 dB out
    }

    func testGateClosesOnNoiseAndStaysOpenOnVoice() {
        var s = VoiceSettings()
        s.gate = GateSettings(enabled: true, thresholdDB: -40, rangeDB: 24)
        let noise = Signals.noise(1.5, amp: 0.002)
        XCTAssertEqual(Signals.db(runChain(s, noise).l[48_000...]) - Signals.db(noise[48_000...]), -24, accuracy: 1)
        let tone = Signals.sine(200, 1.5, amp: 0.3)
        XCTAssertEqual(Signals.db(runChain(s, tone).l[48_000...]), Signals.db(tone[48_000...]), accuracy: 0.2)
    }

    func testDeEsserOnlyTouchesSibilants() {
        var s = VoiceSettings()
        s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -30, rangeDB: 9)
        let ess = Signals.sine(6300, 1, amp: 0.3), vowel = Signals.sine(500, 1, amp: 0.3)
        XCTAssertLessThan(Signals.db(runChain(s, ess).l[24_000...]) - Signals.db(ess[24_000...]), -7)
        XCTAssertEqual(Signals.db(runChain(s, vowel).l[24_000...]), Signals.db(vowel[24_000...]), accuracy: 0.3)
    }

    func testLevelerEvensOutLevels() {
        var s = VoiceSettings()
        s.leveler.enabled = true
        let x = Signals.voice(6, amp: 0.05, pauses: false) + Signals.voice(6, amp: 0.4, pauses: false)
        let y = runChain(s, x).l
        let before = Signals.db(x[(9 * 48_000)...]) - Signals.db(x[(3 * 48_000)..<(6 * 48_000)])
        let after = Signals.db(y[(9 * 48_000)...]) - Signals.db(y[(3 * 48_000)..<(6 * 48_000)])
        XCTAssertGreaterThan(before, 15)
        XCTAssertLessThan(after, before - 10)
    }

    func testPitchShiftMovesFundamental() {
        let x = Signals.voice(3, pitch: 150, pauses: false)
        for st: Float in [-2, -5, 4] {
            var s = VoiceSettings()
            s.pitch = PitchSettings(semitones: st, preserveFormants: true)
            let y = runChain(s, x).l
            let ratio = Signals.pitch(y[60_000..<72_000]) / Signals.pitch(x[60_000..<72_000])
            XCTAssertEqual(12 * log2f(ratio), st, accuracy: 0.5)
        }
    }

    func testFormantsStayWhenPitchMoves() {
        // Broad noise shaped by one resonance: its centre must stay when formants are preserved.
        var bp = Biquad(.bandPass, 1500, q: 5)
        let x = Signals.voice(3, pitch: 100, amp: 1, pauses: false).enumerated().map { i, _ in i % 480 == 0 ? bp.tick(1) : bp.tick(0) }
        func centroid(_ y: [Float]) -> Float {
            let n = 16_384, fft = FFT(size: n), re = FloatBuffer(n), im = FloatBuffer(n)
            for i in 0..<n { re.p[i] = y[60_000 + i] * (0.5 - 0.5 * cosf(2 * .pi * Float(i) / Float(n))) }
            fft.forward(re.p, im.p)
            var a: Float = 0, b: Float = 0
            for k in 170..<1400 { let p = re.p[k] * re.p[k] + im.p[k] * im.p[k]; a += p * Float(k); b += p }
            return a / b * 48_000 / Float(n)
        }
        var keep = VoiceSettings(), move = VoiceSettings()
        keep.pitch = PitchSettings(semitones: -5, preserveFormants: true)
        move.pitch = PitchSettings(semitones: -5, preserveFormants: false)
        let c0 = centroid(x), cKeep = centroid(runChain(keep, x).l), cMove = centroid(runChain(move, x).l)
        XCTAssertEqual(cKeep / c0, 1, accuracy: 0.08)
        XCTAssertLessThan(cMove / c0, 0.85)
    }

    func testStretcherKeepsLengthAndPitch() {
        let x = Signals.sine(220, 4)
        let st = TimeStretcher()
        for speed in [0.25, 0.5, 1.5, 3.0] {
            st.seek(to: 0)
            st.set(speed: speed, pitch: 1)
            var l = [Float](repeating: 0, count: 48_000), r = l
            st.process(&l, &r, l.count) { p, n, a, b in
                for i in 0..<n { a[i] = p + i >= 0 && p + i < x.count ? x[p + i] : 0; b[i] = a[i] }
            }
            XCTAssertEqual(Signals.pitch(l[10_000..<22_000]), 220, accuracy: 2.5, "speed \(speed)")
            XCTAssertEqual(Signals.db(l[5000...]), Signals.db(x[...]), accuracy: 0.6, "speed \(speed)")
        }
    }

    func testMonoAndWiden() {
        var s = VoiceSettings()
        s.output.channelMode = .mono
        let a = Signals.sine(300, 1, amp: 0.4), silent = [Float](repeating: 0, count: a.count)
        let y = runChain(s, a, right: silent)
        XCTAssertEqual(Signals.db(y.l[24_000..<40_000]), Signals.db(y.r[24_000..<40_000]), accuracy: 0.01)
        XCTAssertEqual(Signals.db(y.l[24_000..<40_000]), Signals.db(a[24_000..<40_000]) - 6, accuracy: 0.1)

        s.output.channelMode = .stereo; s.output.widen = 1
        let v = Signals.voice(1, pauses: false)
        let w = runChain(s, v)
        XCTAssertGreaterThan(Signals.db(zip(w.l, w.r).map { $0 - $1 }[...]), Signals.db(v[...]) - 12)
        for i in stride(from: 24_000, to: 40_000, by: 11) { XCTAssertEqual((w.l[i] + w.r[i]) / 2, v[i], accuracy: 1e-4) }
    }

    func testEchoAndReverbTails() {
        var x = [Float](repeating: 0, count: 48_000 * 2)
        x[100] = 0.8
        var s = VoiceSettings()
        s.space.echoMix = 0.5; s.space.echoMS = 300
        let e = runChain(s, x).l
        XCTAssertGreaterThan(Signals.rms(e[14_450..<14_560]), 0.02)
        XCTAssertLessThan(Signals.rms(e[5000..<14_000]), 1e-4)
        s = VoiceSettings(); s.space.reverbMix = 0.5
        let r = runChain(s, x)
        XCTAssertGreaterThan(Signals.rms(r.l[10_000..<20_000]), 1e-4)
        XCTAssertGreaterThan(Signals.db(r.l[5000..<10_000]) - Signals.db(r.l[60_000..<65_000]), 20)
        XCTAssertNotEqual(r.l[9000], r.r[9000])
    }

    func testBypassReturnsTheOriginal() {
        let x = Signals.voice(2)
        let y = runChain(VoicePreset.deepVoice.settings, x, bypass: true).l
        for i in stride(from: 0, to: x.count, by: 13) { XCTAssertEqual(y[i], x[i], accuracy: 1e-6) }
    }

    func testBlockSizeDoesNotMatter() {
        let x = Signals.voice(1.5)
        var s = VoicePreset.deepVoice.settings
        s.noise.strength = 0.8
        let a = runChain(s, x, block: 512).l, b = runChain(s, x, block: 137).l
        let diff = zip(a, b).map { $0 - $1 }
        XCTAssertLessThan(Signals.db(diff[...]) - Signals.db(a[...]), -45)
    }
}

final class NoiseReductionTests: XCTestCase {
    private func reduce(_ x: [Float], _ strength: Float, isolation: Float = 0, hum: Float = 0) -> [Float] {
        var s = VoiceSettings()
        s.noise = NoiseReductionSettings(strength: strength, isolation: isolation, humHz: hum)
        return runChain(s, x).l
    }

    func testRemovesSteadyNoiseProgressively() {
        let x = Signals.noise(4, amp: 0.03)
        let tail = 96_000..<180_000
        let base = Signals.db(x[tail])
        var last: Float = 0
        for p in NoisePreset.allCases {
            let cut = base - Signals.db(reduce(x, p.strength)[tail])
            XCTAssertGreaterThan(cut, last + 2, "\(p)")
            last = cut
        }
        XCTAssertGreaterThan(last, 20)
        print("hiss cut", last)
        // Fan-like rumble is what the network was trained on.
        var lp: Float = 0
        let fan = x.map { v -> Float in lp += 0.05 * (v - lp); return lp * 5 }
        XCTAssertGreaterThan(Signals.db(fan[tail]) - Signals.db(reduce(fan, 1)[tail]), 35)
    }

    func testZeroStrengthIsTransparent() {
        let x = Signals.noise(1, amp: 0.1)
        let y = reduce(x, 0)
        for i in stride(from: 0, to: x.count, by: 17) { XCTAssertEqual(y[i], x[i], accuracy: 1e-6) }
    }

    func testHumNotch() {
        let hum = zip(Signals.sine(50, 3, amp: 0.05), Signals.sine(150, 3, amp: 0.03)).map { $0 + $1 }
        let y = reduce(hum, 0, hum: 50)
        XCTAssertLessThan(Signals.db(y[96_000..<140_000]) - Signals.db(hum[96_000..<140_000]), -35)
    }

    /// The dry path must line up with the network output, otherwise partial strengths comb-filter.
    func testDryAndWetAreAligned() throws {
        let x = try speech()
        let wet = reduce(x, 1), half = reduce(x, 0.35)
        let from = 48_000, count = 48_000
        XCTAssertEqual(Signals.lag(x, wet, max: 400, from: from, count: count), 0)
        XCTAssertEqual(Signals.db(half[from..<(from + count)]), Signals.db(x[from..<(from + count)]), accuracy: 1.5)
    }

    /// Real speech (synthesised by espeak-ng, see Fixtures) in noise at 10 dB SNR.
    func testSpeechSurvivesAndNoiseDrops() throws {
        let clean = try speech()
        let level = Signals.rms(clean[...])
        let noise = Signals.noise(Float(clean.count) / 48_000, amp: level / 3.16 * 1.732)
        let noisy = zip(clean, noise).map { $0 + $1 }
        let y = reduce(noisy, 1)
        for v in [Float(0.35), 0.65, 1] { print("SNR in", snrOf(noisy, clean), "strength", v, "out", snrOf(reduce(noisy, v), clean)) }
        XCTAssertGreaterThan(snrOf(y, clean), snrOf(noisy, clean) + 4)
        XCTAssertEqual(Signals.db(y[24_000...]), Signals.db(clean[24_000...]), accuracy: 2)
    }

    private func snrOf(_ v: [Float], _ clean: [Float]) -> Float {
        let e = zip(v, clean).map { $0 - $1 }
        return Signals.db(clean[24_000...]) - Signals.db(e[24_000...])
    }

    private func speech() throws -> [Float] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "speech", withExtension: "s16", subdirectory: "Fixtures"))
        let d = try Data(contentsOf: url)
        // Stored at 24 kHz; the engine resampler brings it to 48 kHz.
        let s = d.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 } }
        let r = Resampler(outputRate: 96_000) // 24k -> 48k is the same 1:2 ratio
        var l: [Float] = [], rr: [Float] = []
        r.process(s, s, s.count, flush: true, into: &l, &rr)
        return l
    }
}
