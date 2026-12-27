import AVFoundation
import MawjaCore
import XCTest
@testable import Mawja

/// Drives the real view model, engine, importer and exporter inside the app.
@MainActor
final class EditorModelTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var model: EditorModel!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try ProjectStore(root: root.appendingPathComponent("Projects"))
        model = EditorModel(project: try store.create(name: "Test"), store: store)
    }

    override func tearDown() async throws {
        model.close()
        try? FileManager.default.removeItem(at: root)
    }

    private func waitForJob(_ seconds: Double = 60) async throws {
        let end = Date().addingTimeInterval(seconds)
        while model.job != nil {
            if Date() > end { return XCTFail("timeout") }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertNil(model.errorMessage)
    }

    private func makeWAV(_ seconds: Int) throws -> URL {
        let url = root.appendingPathComponent("tone \(seconds).wav")
        let w = try WAVWriter(url: url, sampleRate: 48_000, bitDepth: 16, mono: true)
        let x = (0..<(48_000 * seconds)).map { n -> Float in
            let t = Float(n) / 48_000
            return t.truncatingRemainder(dividingBy: 3) < 2 ? 0.3 * sinf(2 * .pi * 220 * t) * (0.6 + 0.4 * sinf(2 * .pi * 4 * t)) : 0
        }
        try w.write(x, x, frames: x.count)
        try w.finish()
        return url
    }

    func testFullWorkflow() async throws {
        model.importFiles([try makeWAV(6), try makeWAV(3)])
        try await waitForJob()
        XCTAssertEqual(model.project.tracks[0].clips.count, 2)
        XCTAssertEqual(Double(model.project.duration), 9 * 48_000, accuracy: 50)
        XCTAssertEqual(model.peaks.count, 2)
        // The untouched originals are kept.
        for a in model.project.assets {
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.mediaFolder(model.project.id).appendingPathComponent(a.originalFile!).path))
        }

        model.seek(to: 48_000)
        model.split()
        XCTAssertEqual(model.project.tracks[0].clips.count, 3)
        model.undo()
        XCTAssertEqual(model.project.tracks[0].clips.count, 2)
        model.redo()
        XCTAssertEqual(model.project.tracks[0].clips.count, 3)

        model.selection = []
        model.removeSilence(SilenceOptions())
        try await waitForJob()
        XCTAssertLessThan(model.project.duration, 8 * 48_000)

        model.studioEnhance(target: -16)
        try await waitForJob()
        XCTAssertEqual(model.track.effects.presetID, EditorModel.enhancePresetID)
        XCTAssertNotNil(model.enhancementReport)

        model.apply(.deepVoice)
        model.setNormalize(true, target: -16)
        try await waitForJob()
        XCTAssertTrue(model.project.master.normalize)

        for f in ExportFormat.allCases {
            model.export(ExportOptions(format: f), name: "نتيجة/1")
            try await waitForJob()
            let url = try XCTUnwrap(model.exportedFile)
            XCTAssertEqual(url.lastPathComponent, "نتيجة-1.\(f.fileExtension)")
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, Double(model.project.duration) / 48_000, accuracy: 0.15)
        }

        model.saveNow()
        let loaded = try store.load(model.project.id)
        XCTAssertEqual(loaded.tracks, model.project.tracks)
    }

    func testMergeAndClipboard() async throws {
        model.importFiles([try makeWAV(3)])
        try await waitForJob()
        model.seek(to: 60_000)
        model.split()
        model.selection = Set(model.project.tracks[0].clips.map(\.id))
        model.mergeSelection()
        XCTAssertEqual(model.project.tracks[0].clips.count, 1, "contiguous parts join instantly")
        model.copy()
        model.seek(to: model.project.duration)
        model.paste()
        XCTAssertEqual(model.project.tracks[0].clips.count, 2)
        model.selection = Set(model.project.tracks[0].clips.map(\.id))
        model.mergeSelection()
        try await waitForJob()
        XCTAssertEqual(model.project.tracks[0].clips.count, 1)
        XCTAssertEqual(Double(model.project.duration), 6 * 48_000, accuracy: 50)
    }

    func testPlaybackAdvances() async throws {
        model.importFiles([try makeWAV(6)])
        try await waitForJob()
        model.seek(to: 0)
        model.play()
        XCTAssertTrue(model.isPlaying)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let at = model.clock.frame
        XCTAssertGreaterThan(at, 24_000)
        XCTAssertLessThan(at, 3 * 48_000)
        model.pause()
        XCTAssertFalse(model.isPlaying)
    }

    func testLanguages() {
        let original = LanguageManager.shared.language
        defer { LanguageManager.shared.language = original }
        LanguageManager.shared.language = .ar
        XCTAssertEqual(L("Export"), "تصدير")
        XCTAssertTrue(LanguageManager.shared.isRTL)
        LanguageManager.shared.language = .en
        XCTAssertEqual(L("Export"), "Export")
    }
}
