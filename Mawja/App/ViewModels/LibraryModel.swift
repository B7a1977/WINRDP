import Combine
import Foundation
import MawjaCore

/// Project list and user presets.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var projects: [ProjectSummary] = []
    @Published private(set) var userPresets: [VoicePreset] = []
    @Published var errorMessage: String?
    let store: ProjectStore

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        do {
            store = try ProjectStore(root: documents.appendingPathComponent("Projects", isDirectory: true))
        } catch {
            // Documents is always writable on a healthy device; fall back so the app still starts.
            store = try! ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("Projects", isDirectory: true))
            errorMessage = userMessage(for: error)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoProject") { DemoProject.install(in: store) }
        #endif
        userPresets = store.loadPresets()
        reload()
    }

    func reload() { projects = store.list() }

    func create() -> Project? {
        perform { try store.create(name: L("Project %d", projects.count + 1)) }
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = perform { try store.rename(id, to: trimmed) }
        reload()
    }

    func duplicate(_ p: ProjectSummary) {
        _ = perform { try store.duplicate(p.id, name: L("%@ copy", p.name)) }
        reload()
    }

    func delete(_ id: UUID) {
        _ = perform { try store.delete(id) }
        reload()
    }

    func open(_ id: UUID) -> Project? { perform { try store.load(id) } }

    func savePreset(name: String, settings: VoiceSettings) -> VoicePreset {
        let p = VoicePreset(name: name, symbol: "star.fill", settings: settings)
        userPresets.append(p)
        _ = perform { try store.savePresets(userPresets) }
        return p
    }

    func deletePreset(_ id: String) {
        userPresets.removeAll { $0.id == id }
        _ = perform { try store.savePresets(userPresets) }
    }

    private func perform<T>(_ work: () throws -> T) -> T? {
        do { return try work() } catch {
            errorMessage = userMessage(for: error)
            return nil
        }
    }
}
