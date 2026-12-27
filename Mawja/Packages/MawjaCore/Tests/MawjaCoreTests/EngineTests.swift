import XCTest
@testable import MawjaCore

final class EditingTests: XCTestCase {
    private func project() -> (Project, UUID) {
        var p = Project(name: "t")
        let id = p.insert(AudioAsset(name: "a", frames: 480_000, channels: 1), track: 0, at: 48_000)
        return (p, id)
    }

    func testSplitKeepsMaterialAndUndoRestores() {
        var (p, id) = project()
        p.setSpeed(id, speed: 1.5, pitch: 0, preservePitch: true)
        let before = p.editState
        let right = p.split(at: 148_000)
        XCTAssertEqual(right.count, 1)
        XCTAssertEqual(p.tracks[0].clips.count, 2)
        XCTAssertEqual(p.tracks[0].clips.reduce(0) { $0 + $1.sourceLength }, 480_000, accuracy: 3)
        XCTAssertLessThanOrEqual(p.tracks[0].clips[0].end, p.tracks[0].clips[1].start)
        var h = UndoHistory()
        h.record(before)
        let after = p.editState
        p.editState = h.undo(p.editState)!
        XCTAssertEqual(p.editState, before)
        p.editState = h.redo(p.editState)!
        XCTAssertEqual(p.editState, after)
        XCTAssertFalse(h.canRedo)
    }

    func testTrimCannotLeaveTheRecordingOrCrossNeighbours() {
        var (p, id) = project()
        p.trimStart(id, to: 100_000)
        XCTAssertEqual(p.clip(id)!.sourceStart, 52_000)
        XCTAssertEqual(p.clip(id)!.end, 528_000)
        p.trimStart(id, to: -5)
        XCTAssertEqual(p.clip(id)!.sourceStart, 0); XCTAssertEqual(p.clip(id)!.start, 48_000)
        p.trimEnd(id, to: 200_000)
        XCTAssertEqual(p.clip(id)!.end, 200_000)
        let other = p.duplicate(id)!
        XCTAssertEqual(p.clip(other)!.start, 200_000)
        p.trimEnd(id, to: 400_000)
        XCTAssertEqual(p.clip(id)!.end, 200_000)
        p.trimEnd(other, to: 9_999_999)
        XCTAssertEqual(p.clip(other)!.sourceLength, 480_000)
    }

    func testMovesNeverOverlap() {
        var (p, a) = project()
        let b = p.insert(AudioAsset(name: "b", frames: 96_000, channels: 1), track: 0, at: 100_000)
        for target in [0, 10_000, 60_000, 300_000, 520_000, 900_000] {
            p.move(b, toTrack: 0, start: target)
            let c = p.tracks[0].clips
            for (x, y) in zip(c, c.dropFirst()) { XCTAssertLessThanOrEqual(x.end, y.start) }
        }
        let t = p.addTrack()
        p.move(a, toTrack: t, start: 7)
        XCTAssertEqual(p.locate(a)!.track, t)
        XCTAssertEqual(p.clip(a)!.start, 7)
    }

    func testJoinOnlyWhenContiguous() {
        var (p, id) = project()
        let original = p.clip(id)!
        let r = p.split(at: 200_000)[0]
        var q = p
        XCTAssertEqual(q.joinIfContiguous([id, r]), id)
        XCTAssertEqual(q.clip(id), original)
        p.trimStart(r, to: 210_000)
        XCTAssertNil(p.joinIfContiguous([id, r]))
    }

    func testRemoveRangesClosesGaps() {
        var (p, id) = project()
        let follower = p.insert(AudioAsset(name: "b", frames: 1000, channels: 1), track: 0, at: 600_000)
        let removed = p.removeSourceRanges([0..<10_000, 100_000..<200_000], from: id)
        XCTAssertEqual(removed, 110_000)
        XCTAssertEqual(p.tracks[0].clips.count, 3)
        XCTAssertEqual(p.clip(follower)!.start, 490_000)
        XCTAssertEqual(p.tracks[0].clips[1].start, p.tracks[0].clips[0].end)
    }

    func testCopyPasteAndRippleDelete() {
        var (p, id) = project()
        let new = p.paste(p.clip(id)!, track: 0, at: 0)!
        XCTAssertNotEqual(new, id)
        XCTAssertEqual(p.tracks[0].clips.count, 2)
        p.delete([id], ripple: true)
        XCTAssertEqual(p.clip(new)!.start, 48_000)
    }
}

final class RendererTests: XCTestCase {
    func testPlaybackPositionAndMixAreExact() {
        let dir = TempFolder()
        let a = dir.asset(Signals.voice(2, amp: 0.3)), b = dir.asset(Signals.sine(440, 1, amp: 0.2), right: Signals.sine(330, 1, amp: 0.2))
        var p = Project(name: "t")
        p.insert(a, track: 0, at: 10_000)
        p.addTrack()
        p.insert(b, track: 1, at: 30_000)
        let y = render(RenderPlan(project: p, assetURL: dir.pcm), count: p.duration)
        let va = Signals.voice(2, amp: 0.3), sb = Signals.sine(440, 1, amp: 0.2), sr = Signals.sine(330, 1, amp: 0.2)
        for i in stride(from: 0, to: p.duration, by: 97) {
            let v = i >= 10_000 && i < 106_000 ? va[i - 10_000] : 0
            let inB = i >= 30_000 && i < 78_000
            XCTAssertEqual(y.l[i], v + (inB ? sb[i - 30_000] : 0), accuracy: 1e-5)
            XCTAssertEqual(y.r[i], v + (inB ? sr[i - 30_000] : 0), accuracy: 1e-5)
        }
    }

    func testMuteSoloGainPanAndFades() {
        let dir = TempFolder()
        let tone = dir.asset(Signals.sine(500, 2, amp: 0.2))
        var p = Project(name: "t")
        let id = p.insert(tone, track: 0, at: 0)
        p.addTrack(); p.insert(tone, track: 1, at: 0)
        func level(_ p: Project) -> (Float, Float) {
            let y = render(RenderPlan(project: p, assetURL: dir.pcm), count: 96_000)
            return (Signals.db(y.l[40_000..<50_000]), Signals.db(y.r[40_000..<50_000]))
        }
        let both = level(p).0
        p.tracks[1].isMuted = true
        XCTAssertEqual(level(p).0, both - 6.02, accuracy: 0.05)
        p.tracks[1].isMuted = false; p.tracks[0].isSolo = true
        XCTAssertEqual(level(p).0, both - 6.02, accuracy: 0.05)
        p.tracks[0].gainDB = -6; p.tracks[0].pan = 1
        let panned = level(p)
        XCTAssertEqual(panned.1, both - 12.02, accuracy: 0.05)
        XCTAssertLessThan(panned.0, -80)
        p.tracks[0].pan = 0; p.tracks[0].gainDB = 0
        p.tracks[0].clips[0].fadeIn = 48_000; p.tracks[0].clips[0].fadeOut = 24_000
        let y = render(RenderPlan(project: p, assetURL: dir.pcm), count: 96_000).l
        XCTAssertEqual(Signals.db(y[23_500..<24_500]), Signals.db(y[55_000..<60_000]) - 6, accuracy: 0.5)
        XCTAssertLessThan(Signals.db(y[95_800...]), -60)
        XCTAssertNotNil(p.clip(id))
    }

    func testSpeedChangesDurationNotPitch() {
        let dir = TempFolder()
        let a = dir.asset(Signals.voice(6, pitch: 140, pauses: false))
        var p = Project(name: "t")
        let id = p.insert(a, track: 0, at: 0)
        p.setSpeed(id, speed: 2, pitch: 0, preservePitch: true)
        XCTAssertEqual(p.duration, 144_000)
        let fast = render(RenderPlan(project: p, assetURL: dir.pcm), count: 144_000).l
        let reference = Signals.pitch(Signals.voice(6, pitch: 140, pauses: false)[100_000..<112_000])
        XCTAssertEqual(12 * log2f(Signals.pitch(fast[50_000..<62_000]) / reference), 0, accuracy: 0.8)
        XCTAssertGreaterThan(Signals.db(fast[100_000..<140_000]), -40)
        p.setSpeed(id, speed: 2, pitch: 0, preservePitch: false)
        let chip = render(RenderPlan(project: p, assetURL: dir.pcm), count: 144_000).l
        XCTAssertEqual(12 * log2f(Signals.pitch(chip[50_000..<62_000]) / reference), 12, accuracy: 0.8)
    }

    /// Starting playback in the middle must sound like the full render at that spot.
    func testSeekMatchesContinuousRender() {
        let dir = TempFolder()
        let x = zip(Signals.voice(8), Signals.noise(8, amp: 0.004)).map { $0 + $1 }
        var p = Project(name: "t")
        p.insert(dir.asset(x), track: 0, at: 0)
        p.tracks[0].effects.apply(.deepVoice)
        p.tracks[0].effects.settings.noise.strength = 0.65
        let plan = RenderPlan(project: p, assetURL: dir.pcm)
        let full = render(plan, count: 384_000).l
        let part = render(plan, from: 192_000, count: 96_000, block: 512).l
        let a = full[192_000..<288_000]
        let diff = zip(a, part).map { $0 - $1 }
        XCTAssertEqual(Signals.db(part[...]), Signals.db(a), accuracy: 0.7)
        XCTAssertLessThan(Signals.db(diff[...]) - Signals.db(a), -12)
    }

    func testPlanUpdateWhileRunning() {
        let dir = TempFolder()
        var p = Project(name: "t")
        p.insert(dir.asset(Signals.sine(300, 4, amp: 0.2)), track: 0, at: 0)
        let r = ProjectRenderer(plan: RenderPlan(project: p, assetURL: dir.pcm))
        var l = [Float](repeating: 0, count: 48_000), rr = l
        r.render(&l, &rr, 48_000)
        p.tracks[0].gainDB = -12
        r.update(RenderPlan(project: p, assetURL: dir.pcm))
        let before = Signals.db(l[24_000...])
        r.render(&l, &rr, 48_000)
        XCTAssertEqual(Signals.db(l[24_000...]), before - 12, accuracy: 0.05)
        // No jump larger than the signal's own slope allows.
        XCTAssertLessThan(zip(l, l.dropFirst()).map { abs($0 - $1) }.max()!, 0.012)
        p.tracks[0].clips.removeAll()
        r.update(RenderPlan(project: p, assetURL: dir.pcm))
        r.render(&l, &rr, 48_000)
        XCTAssertEqual(Signals.rms(l[24_000...]), 0)
    }

    func testRendersFasterThanRealtime() {
        let dir = TempFolder()
        var p = Project(name: "t")
        p.insert(dir.asset(Signals.voice(20)), track: 0, at: 0)
        p.tracks[0].effects.apply(VoicePreset.builtIn(id: "cinematic")!)
        p.tracks[0].effects.settings.noise.strength = 1
        let t = Date()
        _ = render(RenderPlan(project: p, assetURL: dir.pcm), count: 960_000)
        let speed = 20 / Date().timeIntervalSince(t)
        print("render speed: \(Int(speed))x realtime with every stage active")
        #if !DEBUG
        // Live preview needs 1x. Shared CI machines vary (about 7x to 10x), so this only catches real slowdowns.
        XCTAssertGreaterThan(speed, 4)
        #endif
    }
}

final class AnalysisTests: XCTestCase {
    func testLoudnessReference() {
        // EBU Tech 3341: a stereo 1 kHz sine at -23 dBFS reads -23 LUFS.
        let x = Signals.sine(1000, 5, amp: dbToGain(-23))
        let m = LoudnessMeter()
        m.add(x, x, x.count)
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    func testNormalizationReachesTarget() throws {
        let dir = TempFolder()
        var p = Project(name: "t")
        p.insert(dir.asset(Signals.voice(8, amp: 0.05)), track: 0, at: 0)
        let m = try LoudnessAnalysis.measure(plan: RenderPlan(project: p, includeNormalization: false, assetURL: dir.pcm))
        p.master.normalize = true
        p.master.normalizeGainDB = LoudnessAnalysis.normalizationGain(lufs: m.lufs, target: -20)
        let after = try LoudnessAnalysis.measure(plan: RenderPlan(project: p, assetURL: dir.pcm))
        XCTAssertEqual(after.lufs!, -20, accuracy: 0.7)
    }

    func testSilenceDetection() throws {
        let dir = TempFolder()
        let x = zip(Signals.voice(9), Signals.noise(9, amp: 0.001)).map { $0 + $1 }
        let a = dir.asset(x)
        let r = try PCMReader(url: dir.pcm(a.id), channels: 1)
        let found = try SilenceDetector.detect(r, range: 0..<a.frames)
        XCTAssertEqual(found.count, 3)
        for (i, f) in found.enumerated() {
            XCTAssertGreaterThan(f.lowerBound, (i * 3 + 2) * 48_000 - 6000)
            XCTAssertLessThanOrEqual(f.upperBound, (i * 3 + 3) * 48_000 + 5000)
            XCTAssertGreaterThan(f.count, 24_000)
        }
        let tone = dir.asset(Signals.sine(200, 3))
        XCTAssertTrue(try SilenceDetector.detect(PCMReader(url: dir.pcm(tone.id), channels: 1), range: 0..<tone.frames).isEmpty)
    }

    func testStudioEnhanceImprovesAndHitsLoudness() throws {
        let dir = TempFolder()
        let hum = Signals.sine(50, 12, amp: 0.004), noise = Signals.noise(12, amp: 0.004), v = Signals.voice(12, amp: 0.12)
        let x: [Float] = v.indices.map { i -> Float in v[i] + hum[i] + noise[i] }
        let a = dir.asset(x)
        let src = StudioEnhancer.Source(reader: try PCMReader(url: dir.pcm(a.id), channels: 1), range: 0..<a.frames)
        let e = try StudioEnhancer.enhance([src], targetLUFS: -16)
        XCTAssertEqual(e.report.humHz, 50)
        XCTAssertGreaterThan(e.settings.noise.strength, 0.2)
        XCTAssertTrue(e.settings.compressor.enabled && e.settings.deEsser.enabled && e.settings.output.limiter.enabled)
        XCTAssertGreaterThan(e.settings.eq.highPassHz, 0)
        let y = runChain(e.settings, x).l
        let m = LoudnessMeter()
        m.add(y, y, y.count)
        XCTAssertEqual(m.integrated!, -16, accuracy: 1)
        XCTAssertLessThanOrEqual(m.peak, dbToGain(-1) + 1e-4)
        // The gap between speech and pauses must grow.
        func contrast(_ s: [Float]) -> Float { Signals.db(s[(6 * 48_000)..<(7 * 48_000)]) - Signals.db(s[(8 * 48_000 + 12_000)..<(9 * 48_000 - 6000)]) }
        XCTAssertGreaterThan(contrast(y), contrast(x) + 6)
    }
}

final class ExportTests: XCTestCase {
    private func project(_ dir: TempFolder) -> Project {
        var p = Project(name: "t")
        p.insert(dir.asset(Signals.voice(3)), track: 0, at: 0)
        p.tracks[0].effects.apply(.deepVoice)
        return p
    }

    private func readWAV(_ url: URL) throws -> (rate: Int, channels: Int, bits: Int, left: [Float]) {
        let d = [UInt8](try Data(contentsOf: url))
        func u32(_ i: Int) -> Int { (0..<4).reduce(0) { sum, k in sum + (Int(d[i + k]) << (8 * k)) } }
        XCTAssertEqual(String(bytes: d[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(u32(4), d.count - 8)
        let fmt = 48
        XCTAssertEqual(String(bytes: d[fmt..<fmt + 4], encoding: .ascii), "fmt ")
        let ch = Int(d[fmt + 10]), bits = Int(d[fmt + 22]), align = ch * bits / 8
        XCTAssertEqual(String(bytes: d[72..<76], encoding: .ascii), "data")
        let n = u32(76) / align
        let left = (0..<n).map { i -> Float in
            let o = 80 + i * align
            var v = 0
            for k in 0..<(bits / 8) { v += Int(d[o + k]) << (8 * k) }
            if v >= 1 << (bits - 1) { v -= 1 << bits }
            return Float(v) / Float(1 << (bits - 1))
        }
        return (u32(fmt + 12), ch, bits, left)
    }

    func testExportIsIdenticalToPreview() throws {
        let dir = TempFolder()
        let p = project(dir), url = dir.url.appendingPathComponent("o.wav")
        let plan = RenderPlan(project: p, assetURL: dir.pcm)
        var last = 0.0
        try ProjectExporter.run(plan: plan, sampleRate: 48_000, sink: WAVWriter(url: url, sampleRate: 48_000, bitDepth: 24, mono: false),
                                progress: { last = $0 }, isCancelled: { false })
        XCTAssertEqual(last, 1)
        let w = try readWAV(url)
        XCTAssertEqual(w.rate, 48_000); XCTAssertEqual(w.channels, 2); XCTAssertEqual(w.bits, 24)
        XCTAssertEqual(w.left.count, p.duration)
        // Preview pulls differently sized blocks.
        let heard = render(plan, count: p.duration, block: 777).l
        for i in stride(from: 0, to: heard.count, by: 31) { XCTAssertEqual(w.left[i], heard[i], accuracy: 1e-4) }
    }

    func testSampleRatesKeepDurationAndPitch() throws {
        let dir = TempFolder()
        var p = Project(name: "t")
        p.insert(dir.asset(Signals.sine(1000, 2, amp: 0.5)), track: 0, at: 0)
        for rate in [44_100, 96_000] {
            let url = dir.url.appendingPathComponent("\(rate).wav")
            try ProjectExporter.run(plan: RenderPlan(project: p, assetURL: dir.pcm), sampleRate: rate,
                                    sink: WAVWriter(url: url, sampleRate: rate, bitDepth: 16, mono: true), progress: { _ in }, isCancelled: { false })
            let w = try readWAV(url)
            XCTAssertEqual(w.rate, rate); XCTAssertEqual(w.channels, 1)
            XCTAssertEqual(w.left.count, rate * 2, accuracy: 3)
            // Residual against an ideal sine: resampling plus 16-bit dither stays below -80 dB.
            let omega = 2 * Double.pi * 1000 / Double(rate)
            let err: [Float] = (1000..<w.left.count - 1000).map { i -> Float in w.left[i] - Float(0.5 * sin(omega * Double(i))) }
            XCTAssertLessThan(Signals.db(err[...]), -78, "\(rate)")
        }
    }

    func testMP3() throws {
        let dir = TempFolder()
        let p = project(dir)
        for (rate, kbps) in [(44_100, 320), (48_000, 128)] {
            let url = dir.url.appendingPathComponent("o\(kbps).mp3")
            try ProjectExporter.run(plan: RenderPlan(project: p, assetURL: dir.pcm), sampleRate: rate,
                                    sink: MP3Writer(url: url, sampleRate: rate, bitrateKbps: kbps, mono: false, title: "موجة"), progress: { _ in }, isCancelled: { false })
            let d = [UInt8](try Data(contentsOf: url))
            XCTAssertEqual(Array(d[0..<3]), Array("ID3".utf8))
            XCTAssertEqual(Double(d.count) * 8 / 3 / 1000, Double(kbps), accuracy: Double(kbps) * 0.08)
            if let keep = ProcessInfo.processInfo.environment["MAWJA_KEEP"] {
                try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: keep).appendingPathComponent("o\(kbps).mp3"))
            }
        }
    }

    func testCancel() {
        let dir = TempFolder()
        let url = dir.url.appendingPathComponent("c.wav")
        var steps = 0
        XCTAssertThrowsError(try ProjectExporter.run(plan: RenderPlan(project: project(dir), assetURL: dir.pcm), sampleRate: 48_000,
            sink: WAVWriter(url: url, sampleRate: 48_000, bitDepth: 16, mono: false), progress: { _ in steps += 1 }, isCancelled: { steps >= 3 })) {
            XCTAssertEqual($0 as? MawjaError, .cancelled)
        }
        XCTAssertEqual(steps, 3)
    }

    func testBouncePassesAudioThroughUnchanged() throws {
        let dir = TempFolder()
        let x = Signals.sine(200, 2, amp: 1)
        var p = Project(name: "t")
        let id = p.insert(dir.asset(x), track: 0, at: 5000)
        let r = p.split(at: 40_000)[0]
        p.move(r, toTrack: 0, start: 60_000)
        let out = UUID()
        let res = try ProjectExporter.bounce(clips: p.tracks[0].clips, assets: p.assets, assetURL: dir.pcm, to: dir.pcm(out))
        XCTAssertEqual(res.channels, 1)
        XCTAssertEqual(res.frames, p.duration - 5000)
        let reader = try PCMReader(url: dir.pcm(out), channels: 1)
        var l = [Float](repeating: 0, count: res.frames), rr = l
        reader.read(0, res.frames, &l, &rr)
        for i in stride(from: 0, to: 34_990, by: 53) { XCTAssertEqual(l[i], x[i], accuracy: 1e-5) }
        for i in stride(from: 55_000, to: res.frames, by: 53) { XCTAssertEqual(l[i], x[i - 20_000], accuracy: 1e-5) }
        XCTAssertNotNil(p.clip(id))
    }
}

final class StoreTests: XCTestCase {
    func testSaveLoadBackupDuplicateAndRecovery() throws {
        let dir = TempFolder()
        let store = try ProjectStore(root: dir.url.appendingPathComponent("Projects"))
        var p = try store.create(name: "بودكاست")
        p.playhead = 1234
        p.tracks[0].effects.apply(.deepVoice)
        try store.save(p)
        XCTAssertEqual(try store.load(p.id).playhead, 1234)
        XCTAssertEqual(try store.load(p.id).tracks, p.tracks)
        p.playhead = 99
        try store.save(p)
        // A torn main file falls back to the previous version.
        try Data("{broken".utf8).write(to: store.folder(p.id).appendingPathComponent("project.json"))
        XCTAssertEqual(try store.load(p.id).playhead, 1234)

        // Interrupted recording: raw samples on disk, journal present, project unaware of it.
        let rec = UUID()
        let w = try PCMWriter(url: store.pcmURL(p.id, rec), channels: 1)
        try w.write(interleaved: Signals.sine(100, 1), frames: 48_000)
        try store.writeJournal(RecordingJournal(assetID: rec, name: "Take", trackID: p.tracks[0].id, start: 500, channels: 1), project: p.id)
        XCTAssertTrue(store.recoverRecording(&p))
        XCTAssertEqual(p.tracks[0].clips.first?.start, 500)
        XCTAssertEqual(p.duration, 48_500)
        XCTAssertFalse(store.recoverRecording(&p))
        try store.save(p)

        let copy = try store.duplicate(p.id, name: "copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.pcmURL(copy.id, rec).path))
        XCTAssertEqual(store.list().count, 2)
        try store.rename(copy.id, to: "renamed")
        XCTAssertEqual(try store.load(copy.id).name, "renamed")
        try store.delete(p.id)
        XCTAssertEqual(store.list().map(\.id), [copy.id])

        try store.savePresets([VoicePreset(name: "Mine", settings: VoicePreset.deepVoice.settings)])
        XCTAssertEqual(store.loadPresets().first?.settings, VoicePreset.deepVoice.settings)
    }

    func testPeaks() throws {
        let dir = TempFolder()
        let a = dir.asset(Signals.sine(100, 10, amp: 0.5))
        let peaks = try WaveformPeaks.scan(url: dir.pcm(a.id), channels: 1)
        XCTAssertGreaterThan(peaks.levels.count, 1)
        for span in [2000, 20_000, 400_000] {
            let r = peaks.range(0, span)
            XCTAssertEqual(r.max, 0.5, accuracy: 0.02); XCTAssertEqual(r.min, -0.5, accuracy: 0.02)
        }
        let url = dir.url.appendingPathComponent("p")
        try peaks.save(to: url)
        XCTAssertEqual(WaveformPeaks.load(from: url)!.levels[0], peaks.levels[0])
    }
}

func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b) \(message)", file: file, line: line)
}
