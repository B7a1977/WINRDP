#if canImport(AVFoundation)
import AVFoundation
import XCTest
@testable import MawjaCore
@testable import MawjaMedia

final class MediaTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func pcm(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).pcm") }

    private func toneProject(seconds: Int = 3) throws -> Project {
        let id = UUID()
        let w = try PCMWriter(url: pcm(id), channels: 1)
        let x = (0..<(48_000 * seconds)).map { 0.4 * sinf(2 * .pi * 440 * Float($0 % 48_000) / 48_000) }
        try w.write(interleaved: x, frames: x.count)
        w.close()
        var p = Project(name: "t")
        p.insert(AudioAsset(id: id, name: "tone", frames: x.count, channels: 1), track: 0, at: 0)
        return p
    }

    /// Every export format is written, then decoded again by the importer.
    func testExportImportRoundTrip() async throws {
        let p = try toneProject()
        let plan = RenderPlan(project: p, assetURL: pcm)
        var cases: [ExportOptions] = []
        for f in ExportFormat.allCases {
            for r in f.sampleRates { cases.append(ExportOptions(format: f, sampleRate: r, bitDepth: 24, bitrateKbps: 320)) }
        }
        cases.append(ExportOptions(format: .wav, bitDepth: 16))
        cases.append(ExportOptions(format: .flac, bitDepth: 16))
        cases.append(ExportOptions(format: .m4a, bitrateKbps: 128, mono: true))
        for o in cases {
            let label = "\(o.format) \(o.sampleRate) \(o.bitDepth) mono:\(o.mono)"
            let url = dir.appendingPathComponent("out.\(o.format.fileExtension)")
            var last = 0.0
            try ExportService.export(plan: plan, options: o, title: "Test", to: url, progress: { last = $0 }, isCancelled: { false })
            XCTAssertEqual(last, 1, label)
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.sampleRate, Double(o.sampleRate), label)
            XCTAssertEqual(file.fileFormat.channelCount, o.mono ? 1 : 2, label)
            if o.format == .flac || o.format == .wav {
                let bits = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? file.fileFormat.settings[AVEncoderBitDepthHintKey] as? Int
                if let bits, bits > 0 { XCTAssertEqual(bits, o.bitDepth, label) }
            }

            let out = pcm(UUID())
            let r = try await MediaImporter.decode(url, to: out)
            XCTAssertEqual(Double(r.frames), 144_000, accuracy: o.format.isLossless ? 100 : 5000, label)
            let reader = try PCMReader(url: out, channels: r.channels)
            var l = [Float](repeating: 0, count: 48_000), rr = l
            reader.read(48_000, 48_000, &l, &rr)
            let rms = (Vec.sumSquares(l, l.count) / Float(l.count)).squareRoot()
            XCTAssertEqual(20 * log10f(rms), 20 * log10f(0.4 / Float(2).squareRoot()), accuracy: 0.3, label)
        }
    }

    func testAACOffers320kbps() {
        XCTAssertTrue(AppleEncoder.aacBitrates(sampleRate: 48_000, mono: false).contains(320))
        XCTAssertTrue(AppleEncoder.aacBitrates(sampleRate: 44_100, mono: false).contains(320))
    }

    func testCancelledExportLeavesNoFile() throws {
        let url = dir.appendingPathComponent("x.m4a")
        XCTAssertThrowsError(try ExportService.export(plan: RenderPlan(project: toneProject(), assetURL: pcm), options: .init(), title: "",
                                                      to: url, progress: { _ in }, isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testVideoAudioExtraction() async throws {
        let url = dir.appendingPathComponent("movie.mov")
        try await makeMovie(url)
        let r = try await MediaImporter.decode(url, to: pcm(UUID()))
        XCTAssertTrue(r.isVideo)
        XCTAssertEqual(Double(r.frames), 48_000, accuracy: 3000)
    }

    /// Files from downloaders and messengers often carry the wrong extension, or none.
    func testWrongExtensionIsImported() async throws {
        let plan = RenderPlan(project: try toneProject(), assetURL: pcm)
        for (format, name) in [(ExportFormat.m4a, "a.mp3"), (.wav, "b.mp3"), (.flac, "c.mp3"), (.mp3, "d.m4a"), (.mp3, "e")] {
            let made = dir.appendingPathComponent("made.\(format.fileExtension)")
            try ExportService.export(plan: plan, options: ExportOptions(format: format), title: "T", to: made, progress: { _ in }, isCancelled: { false })
            let url = dir.appendingPathComponent(name)
            try FileManager.default.moveItem(at: made, to: url)
            XCTAssertEqual(MediaImporter.actualExtension(of: url), format.fileExtension, name)
            let r = try await MediaImporter.decode(url, to: pcm(UUID()))
            XCTAssertEqual(Double(r.frames), 144_000, accuracy: 5000, name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), name)
        }
    }

    func testGarbageIsRejected() async {
        let url = dir.appendingPathComponent("bad.mp3")
        try? Data("not audio".utf8).write(to: url)
        let out = pcm(UUID())
        do { _ = try await MediaImporter.decode(url, to: out); XCTFail("accepted") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    private func makeMovie(_ url: URL) async throws {
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
        v.expectsMediaDataInRealTime = false; a.expectsMediaDataInRealTime = false
        w.add(v); w.add(a)
        XCTAssertTrue(w.startWriting())
        w.startSession(atSourceTime: .zero)
        for i in 0..<10 {
            while !v.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
            adaptor.append(pb!, withPresentationTime: CMTime(value: Int64(i), timescale: 10))
        }
        v.markAsFinished()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for i in 0..<44_100 { buffer.floatChannelData![0][i] = 0.3 * sinf(2 * .pi * 300 * Float(i) / 44_100) }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: 44_100, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList)
        while !a.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(a.append(sample!))
        a.markAsFinished()
        await w.finishWriting()
        XCTAssertEqual(w.status, .completed)
    }
}
#endif
