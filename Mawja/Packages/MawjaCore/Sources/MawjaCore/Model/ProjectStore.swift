import Foundation

public struct ProjectSummary: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var modifiedAt: Date
    public var duration: Int
    public var trackCount: Int
}

/// Written while a recording is running, so it can be recovered after a crash.
public struct RecordingJournal: Codable, Equatable, Sendable {
    public var assetID: UUID
    public var name: String
    public var trackID: UUID
    public var start: Int
    public var channels: Int
    public init(assetID: UUID, name: String, trackID: UUID, start: Int, channels: Int) {
        self.assetID = assetID; self.name = name; self.trackID = trackID; self.start = start; self.channels = channels
    }
}

/// On-disk layout of one project:
///   project.json, project.backup.json, recording.json (only while recording)
///   Media/  untouched originals
///   Audio/  <asset>.pcm (decoded 48 kHz float) and <asset>.peaks
public final class ProjectStore: @unchecked Sendable {
    public let root: URL
    private let fm = FileManager.default

    public init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func mediaFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("Media", isDirectory: true) }
    public func audioFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("Audio", isDirectory: true) }
    public func pcmURL(_ project: UUID, _ asset: UUID) -> URL { audioFolder(project).appendingPathComponent("\(asset.uuidString).pcm") }
    public func peaksURL(_ project: UUID, _ asset: UUID) -> URL { audioFolder(project).appendingPathComponent("\(asset.uuidString).peaks") }
    private func file(_ id: UUID) -> URL { folder(id).appendingPathComponent("project.json") }
    private func backup(_ id: UUID) -> URL { folder(id).appendingPathComponent("project.backup.json") }
    private func journalURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("recording.json") }

    public func create(name: String) throws -> Project {
        let p = Project(name: name)
        try prepareFolders(p.id)
        try save(p)
        return p
    }

    private func prepareFolders(_ id: UUID) throws {
        try fm.createDirectory(at: mediaFolder(id), withIntermediateDirectories: true)
        try fm.createDirectory(at: audioFolder(id), withIntermediateDirectories: true)
    }

    /// Atomic replace; the previous good version stays available as a backup.
    public func save(_ project: Project) throws {
        let data = try JSONEncoder().encode(project)
        let url = file(project.id), old = backup(project.id)
        if let current = try? Data(contentsOf: url), (try? JSONDecoder().decode(Project.self, from: current)) != nil {
            try? current.write(to: old, options: .atomic)
        }
        try data.write(to: url, options: .atomic)
    }

    public func load(_ id: UUID) throws -> Project {
        for url in [file(id), backup(id)] {
            if let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Project.self, from: d) { return p }
        }
        throw MawjaError.corruptProject
    }

    public func list() -> [ProjectSummary] {
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { UUID(uuidString: $0.lastPathComponent) }
            .compactMap { try? load($0) }
            .map { ProjectSummary(id: $0.id, name: $0.name, modifiedAt: $0.modifiedAt, duration: $0.duration, trackCount: $0.tracks.count) }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    public func rename(_ id: UUID, to name: String) throws {
        var p = try load(id)
        p.name = name
        p.modifiedAt = Date()
        try save(p)
    }

    public func duplicate(_ id: UUID, name: String) throws -> Project {
        var p = try load(id)
        p.id = UUID()
        p.name = name
        p.createdAt = Date(); p.modifiedAt = Date()
        // Copies are cheap on APFS (clones), and keep the projects independent.
        try fm.copyItem(at: folder(id), to: folder(p.id))
        for url in [file(p.id), backup(p.id), journalURL(p.id)] { try? fm.removeItem(at: url) }
        try save(p)
        return p
    }

    public func delete(_ id: UUID) throws { try fm.removeItem(at: folder(id)) }

    // MARK: Recording journal

    public func writeJournal(_ j: RecordingJournal, project: UUID) throws {
        try JSONEncoder().encode(j).write(to: journalURL(project), options: .atomic)
    }

    public func clearJournal(project: UUID) { try? fm.removeItem(at: journalURL(project)) }

    /// Turns the remains of an interrupted recording into a normal clip. Returns true when something was recovered.
    public func recoverRecording(_ project: inout Project) -> Bool {
        guard let d = try? Data(contentsOf: journalURL(project.id)),
              let j = try? JSONDecoder().decode(RecordingJournal.self, from: d) else { return false }
        defer { clearJournal(project: project.id) }
        guard project.asset(j.assetID) == nil,
              let reader = try? PCMReader(url: pcmURL(project.id, j.assetID), channels: j.channels),
              reader.frames > projectSampleRate / 10 else { return false }
        let t = project.tracks.firstIndex { $0.id == j.trackID } ?? project.addTrack()
        project.insert(AudioAsset(id: j.assetID, name: j.name, frames: reader.frames, channels: j.channels), track: t, at: j.start)
        return true
    }

    /// Deletes audio of assets the project no longer references. Call only when undo history is gone.
    public func removeOrphans(_ project: Project) {
        let known = Set(project.assets.map(\.id.uuidString))
        for url in (try? fm.contentsOfDirectory(at: audioFolder(project.id), includingPropertiesForKeys: nil)) ?? [] {
            if !known.contains(url.deletingPathExtension().lastPathComponent) { try? fm.removeItem(at: url) }
        }
    }

    // MARK: User presets

    private var presetsURL: URL { root.deletingLastPathComponent().appendingPathComponent("Presets.json") }

    public func loadPresets() -> [VoicePreset] {
        guard let d = try? Data(contentsOf: presetsURL) else { return [] }
        return (try? JSONDecoder().decode([VoicePreset].self, from: d)) ?? []
    }

    public func savePresets(_ p: [VoicePreset]) throws { try JSONEncoder().encode(p).write(to: presetsURL, options: .atomic) }
}
