import Foundation

public let projectSampleRate = Int(AudioConstants.sampleRate)

/// A decoded recording or imported file. The original is never modified.
public struct AudioAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Frames at 48 kHz.
    public var frames: Int
    public var channels: Int
    /// Untouched source file inside the project's Media folder; nil when the PCM is the original
    /// (recordings, audio taken out of a video, merged clips).
    public var originalFile: String?

    public init(id: UUID = UUID(), name: String, frames: Int, channels: Int, originalFile: String? = nil) {
        self.id = id; self.name = name; self.frames = frames; self.channels = channels; self.originalFile = originalFile
    }
}

/// A window onto an asset, placed on a track. All positions are frames at 48 kHz.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var assetID: UUID
    public var name: String
    public var start: Int
    public var sourceStart: Int
    public var sourceLength: Int
    public var gainDB: Float = 0
    public var fadeIn = 0
    public var fadeOut = 0
    public var speed: Double = 1
    public var pitchSemitones: Float = 0
    public var preservePitch = true

    public init(assetID: UUID, name: String, start: Int, sourceStart: Int = 0, sourceLength: Int) {
        self.assetID = assetID; self.name = name; self.start = start
        self.sourceStart = sourceStart; self.sourceLength = sourceLength
    }

    public var length: Int { max(1, Int((Double(sourceLength) / speed).rounded())) }
    public var end: Int { start + length }
    public var pitchRatio: Double { pow(2, Double(pitchSemitones) / 12) * (preservePitch ? 1 : speed) }
    var isPlain: Bool { speed == 1 && abs(pitchRatio - 1) < 1e-6 }

    /// Fades that always fit inside the clip.
    public var fittedFades: (in: Int, out: Int) {
        let total = fadeIn + fadeOut
        guard total > length, total > 0 else { return (fadeIn, fadeOut) }
        let k = Double(length) / Double(total)
        return (Int(Double(fadeIn) * k), Int(Double(fadeOut) * k))
    }
}

public struct Track: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var clips: [Clip] = []
    public var gainDB: Float = 0
    public var pan: Float = 0
    public var isMuted = false
    public var isSolo = false
    public var effects = TrackEffects()
    public init(name: String) { self.name = name }
    public var end: Int { clips.map(\.end).max() ?? 0 }
}

public struct MasterSettings: Codable, Equatable, Sendable {
    public var gainDB: Float = 0
    /// Loudness normalization target; the measured correction is stored so that preview and
    /// export always use the same gain.
    public var normalize = false
    public var targetLUFS: Float = -16
    public var normalizeGainDB: Float = 0
    public init() {}
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var createdAt = Date()
    public var modifiedAt = Date()
    public var assets: [AudioAsset] = []
    public var tracks: [Track] = []
    public var master = MasterSettings()
    // Editing session, restored on open.
    public var playhead = 0
    public var pixelsPerSecond: Double = 60

    public init(name: String) {
        self.name = name
        tracks = [Track(name: "1")]
    }

    public var duration: Int { tracks.map(\.end).max() ?? 0 }
    public func asset(_ id: UUID) -> AudioAsset? { assets.first { $0.id == id } }

    public func locate(_ clipID: UUID) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == clipID }) { return (t, c) }
        }
        return nil
    }

    public func clip(_ id: UUID) -> Clip? { locate(id).map { tracks[$0.track].clips[$0.clip] } }

    /// Only the parts that belong to an undo step.
    public struct EditState: Equatable, Sendable {
        var assets: [AudioAsset]
        var tracks: [Track]
        var master: MasterSettings
    }

    public var editState: EditState {
        get { EditState(assets: assets, tracks: tracks, master: master) }
        set { assets = newValue.assets; tracks = newValue.tracks; master = newValue.master }
    }
}
