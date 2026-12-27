#if canImport(AVFoundation)
import AudioToolbox
import AVFoundation
import MawjaCore

/// Decodes any audio or video file iOS can read to the project's 48 kHz PCM, in chunks.
public enum MediaImporter {
    public struct Result: Sendable {
        public var frames: Int
        public var channels: Int
        public var peaks: WaveformPeaks
        public var isVideo: Bool
    }

    public static func decode(_ url: URL, to pcmURL: URL, progress: @escaping (Double) -> Void = { _ in },
                              isCancelled: @escaping () -> Bool = { false }) async throws -> Result {
        // iOS trusts the file extension, but downloaded "mp3" files are often really M4A.
        if let real = actualExtension(of: url) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let renamed = folder.appendingPathComponent("audio.\(real)")
            do { try FileManager.default.linkItem(at: url, to: renamed) } catch { try FileManager.default.copyItem(at: url, to: renamed) }
            return try await decodeFile(renamed, to: pcmURL, progress: progress, isCancelled: isCancelled)
        }
        return try await decodeFile(url, to: pcmURL, progress: progress, isCancelled: isCancelled)
    }

    /// The extension the content calls for, or nil if the current one already fits or the content is unknown.
    static func actualExtension(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 12), data.count == 12 else { return nil }
        let b = [UInt8](data)
        func tag(_ at: Int, _ s: String) -> Bool { Array(b[at..<(at + s.utf8.count)]) == Array(s.utf8) }
        let fits: [String]
        if tag(4, "ftyp") { fits = ["m4a", "mp4", "mov", "m4v", "m4b", "m4r", "3gp", "3g2"] }
        else if tag(0, "RIFF"), tag(8, "WAVE") { fits = ["wav", "wave"] }
        else if tag(0, "fLaC") { fits = ["flac"] }
        else if tag(0, "FORM") { fits = ["aiff", "aif", "aifc"] }
        else if tag(0, "caff") { fits = ["caf"] }
        else if tag(0, "ID3") { fits = ["mp3", "aac", "aiff", "aif", "wav", "flac"] }
        else if b[0] == 0xFF, b[1] & 0xF6 == 0xF0 { fits = ["aac", "adts"] }
        else if b[0] == 0xFF, b[1] & 0xE0 == 0xE0, b[1] & 0x06 != 0 { fits = ["mp3", "mp2", "mpga", "mpeg", "mpg"] }
        else { return nil }
        return fits.contains(url.pathExtension.lowercased()) ? nil : fits[0]
    }

    private static func decodeFile(_ url: URL, to pcmURL: URL, progress: @escaping (Double) -> Void,
                                   isCancelled: @escaping () -> Bool) async throws -> Result {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let isVideo = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).contains { _ in true }
        do {
            // Movies go straight to AVAssetReader; everything else gets the sample-accurate path first.
            if !isVideo {
                do {
                    return try decodeAudioFile(url, to: pcmURL, progress: progress, isCancelled: isCancelled)
                } catch let e as MawjaError where e == .cancelled || e == .diskFull {
                    throw e
                } catch {
                    // Fall through to AVAssetReader.
                }
            }
            var r = try await decodeAsset(asset, to: pcmURL, progress: progress, isCancelled: isCancelled)
            r.isVideo = isVideo
            return r
        } catch {
            try? FileManager.default.removeItem(at: pcmURL)
            throw error
        }
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw MawjaError.encoder("\(what) \(status)") }
    }

    private static func decodeAudioFile(_ url: URL, to pcmURL: URL, progress: (Double) -> Void, isCancelled: () -> Bool) throws -> Result {
        var ref: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &ref) == noErr, let file = ref else { throw MawjaError.unsupportedFormat }
        defer { ExtAudioFileDispose(file) }

        var source = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &source), "format")
        let sourceChannels = max(1, Int(source.mChannelsPerFrame))
        guard sourceChannels <= 8, source.mSampleRate > 0 else { throw MawjaError.unsupportedFormat }

        var client = AudioStreamBasicDescription(
            mSampleRate: AudioConstants.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * sourceChannels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * sourceChannels),
            mChannelsPerFrame: UInt32(sourceChannels), mBitsPerChannel: 32, mReserved: 0
        )
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client), "client format")
        if source.mSampleRate != AudioConstants.sampleRate { useBestResampler(file) }

        var sourceFrames: Int64 = 0
        size = 8
        ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &sourceFrames)
        let expected = max(1, Double(sourceFrames) * AudioConstants.sampleRate / source.mSampleRate)

        let channels = min(sourceChannels, 2)
        let writer = try PCMWriter(url: pcmURL, channels: channels)
        defer { writer.close() }
        let chunk = 16_384
        let raw = FloatBuffer(chunk * sourceChannels), out = FloatBuffer(chunk * 2)
        while true {
            if isCancelled() { throw MawjaError.cancelled }
            var frames = UInt32(chunk)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(sourceChannels), mDataByteSize: UInt32(chunk * sourceChannels * 4), mData: raw.p))
            try check(ExtAudioFileRead(file, &frames, &list), "read")
            if frames == 0 { break }
            let n = Int(frames)
            if sourceChannels <= 2 {
                try writer.write(interleaved: raw.p, frames: n)
            } else {
                downmix(raw.p, sourceChannels, out.p, n)
                try writer.write(interleaved: out.p, frames: n)
            }
            progress(min(1, Double(writer.frames) / expected))
        }
        guard writer.frames > 0 else { throw MawjaError.noAudioTrack }
        return Result(frames: writer.frames, channels: channels, peaks: writer.peaks.finish(), isVideo: false)
    }

    private static func useBestResampler(_ file: ExtAudioFileRef) {
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr, let converter else { return }
        var quality = kAudioConverterQuality_Max
        AudioConverterSetProperty(converter, kAudioConverterSampleRateConverterQuality, 4, &quality)
        // Passing a null config makes ExtAudioFile pick up the converter's new settings.
        var config: UnsafeRawPointer? = nil
        ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<UnsafeRawPointer?>.size), &config)
    }

    /// Film order (L R C LFE Ls Rs ...): centre and surrounds at -3 dB, LFE dropped.
    private static func downmix(_ x: FloatPtr, _ channels: Int, _ out: FloatPtr, _ n: Int) {
        for i in 0..<n {
            let f = x + i * channels
            var l = f[0], r = f[1]
            if channels >= 3 { l += 0.707 * f[2]; r += 0.707 * f[2] }
            for c in stride(from: 4, to: channels, by: 2) {
                l += 0.707 * f[c]
                r += 0.707 * f[min(c + 1, channels - 1)]
            }
            out[2 * i] = l * 0.5; out[2 * i + 1] = r * 0.5
        }
    }

    private static func decodeAsset(_ asset: AVURLAsset, to pcmURL: URL, progress: (Double) -> Void, isCancelled: () -> Bool) async throws -> Result {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MawjaError.noAudioTrack }
        let duration = try await asset.load(.duration).seconds
        let formats = try await track.load(.formatDescriptions)
        let sourceChannels = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 2
        let channels = min(max(Int(sourceChannels), 1), 2)

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw MawjaError.unsupportedFormat }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioConstants.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MawjaError.unsupportedFormat }
        reader.add(output)
        guard reader.startReading() else { throw MawjaError.unsupportedFormat }

        let writer = try PCMWriter(url: pcmURL, channels: channels)
        defer { writer.close() }
        var scratch = [Float]()
        while let sample = output.copyNextSampleBuffer() {
            if isCancelled() { reader.cancelReading(); throw MawjaError.cancelled }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / 4
            if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
            let status = scratch.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { throw MawjaError.unsupportedFormat }
            try writer.write(interleaved: scratch, frames: count / channels)
            if duration > 0 { progress(min(1, Double(writer.frames) / (duration * AudioConstants.sampleRate))) }
        }
        guard reader.status == .completed else { throw MawjaError.unsupportedFormat }
        guard writer.frames > 0 else { throw MawjaError.noAudioTrack }
        return Result(frames: writer.frames, channels: channels, peaks: writer.peaks.finish(), isVideo: false)
    }
}
#endif
