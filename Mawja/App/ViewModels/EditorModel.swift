import AVFoundation
import MawjaCore
import MawjaMedia
import SwiftUI
import UIKit

enum EditorPanel: String, Identifiable, CaseIterable {
    case edit, volume, enhance, noise, filters, equalizer, effects, speed, track
    var id: String { rawValue }
}

/// A cancellable background job shown in the progress overlay.
@MainActor
final class BusyJob: ObservableObject, Identifiable {
    let id = UUID()
    let title: String
    @Published var progress = 0.0
    let flag = CancelFlag()
    init(title: String) { self.title = title }
}

/// Thread-safe cancellation flag read by the processing loops.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

struct LiveRecording: Equatable {
    var assetID: UUID
    var track: Int
    var start: Int
    var peaks: [Int8] = []
    var frames = 0
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var project: Project
    @Published var selection: Set<UUID> = []
    @Published var selectedTrackID: UUID
    @Published var panel: EditorPanel?
    @Published private(set) var isPlaying = false
    @Published private(set) var recording: LiveRecording?
    @Published private(set) var peaks: [UUID: WaveformPeaks] = [:]
    @Published private(set) var job: BusyJob?
    @Published private(set) var history = UndoHistory()
    @Published private(set) var clipboard: [Clip] = []
    @Published var compareOriginal = false { didSet { if compareOriginal != oldValue { pushPlan() } } }
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published private(set) var enhancementReport: VoiceReport?
    @Published private(set) var measuredLUFS: Float?
    @Published private(set) var exportedFile: URL?

    let clock = PlaybackClock()
    let store: ProjectStore
    private let engine = PlaybackEngine()
    private let recorder = AudioRecorder()
    private let session = AudioSession()
    private var liveBase: Project.EditState?
    private var saveTask: Task<Void, Never>?
    private var resumeAfterInterruption = false
    private var closed = false

    init(project: Project, store: ProjectStore) {
        var p = project
        self.store = store
        // The undo history starts empty, so audio that no clip uses can really go now.
        let unused = p.unusedAssetIDs
        let recovered = store.recoverRecording(&p)
        for a in p.assets where unused.contains(a.id) {
            if let f = a.originalFile { try? FileManager.default.removeItem(at: store.mediaFolder(p.id).appendingPathComponent(f)) }
        }
        p.assets.removeAll { unused.contains($0.id) }
        store.removeOrphans(p)
        if p.tracks.isEmpty { p.addTrack() }
        self.project = p
        selectedTrackID = p.tracks[0].id
        clock.set(frame: p.playhead)

        engine.onFinished = { [weak self] in self?.playbackFinished() }
        clock.onTick = { [weak self] in self?.tick() }
        session.onEvent = { [weak self] e in self?.handle(e) }
        pushPlan()
        if recovered {
            toast = L("An interrupted recording was recovered.")
            saveNow()
        }
        prepareAssets()
    }

    // MARK: Derived state

    var duration: Int { max(project.duration, recording.map { $0.start + $0.frames } ?? 0) }
    var trackIndex: Int { project.tracks.firstIndex { $0.id == selectedTrackID } ?? 0 }
    var track: Track { project.tracks[trackIndex] }
    var selectedClip: Clip? { selection.count == 1 ? selection.first.flatMap(project.clip) : nil }
    var hasContent: Bool { project.duration > 0 }

    /// Clips an operation applies to: the selection, or whatever lies under the playhead on the current track.
    var targetClips: [Clip] {
        if !selection.isEmpty { return project.tracks.flatMap(\.clips).filter { selection.contains($0.id) } }
        return track.clips.filter { $0.start <= clock.frame && clock.frame < $0.end }
    }

    private func assetURL(_ id: UUID) -> URL { store.pcmURL(project.id, id) }

    private func makePlan(bypass: Bool = false, normalize: Bool = true) -> RenderPlan {
        let store = self.store, id = project.id
        return RenderPlan(project: project, bypassEffects: bypass, includeNormalization: normalize) { store.pcmURL(id, $0) }
    }

    private func pushPlan() { engine.setPlan(makePlan(bypass: compareOriginal)) }

    // MARK: Editing

    /// One undoable change.
    func edit(_ change: (inout Project) -> Void) {
        commitLive()
        let before = project.editState
        change(&project)
        guard project.editState != before else { return }
        history.record(before)
        didChange()
    }

    /// A step of a continuous gesture; everything until `commitLive` becomes one undo step.
    func liveEdit(_ change: (inout Project) -> Void) {
        if liveBase == nil { liveBase = project.editState }
        change(&project)
        pushPlan()
    }

    /// Like `liveEdit`, but always starting from the state before the gesture.
    func liveEditFromBase(_ change: (inout Project) -> Void) {
        if liveBase == nil { liveBase = project.editState }
        project.editState = liveBase!
        change(&project)
        pushPlan()
    }

    func commitLive() {
        guard let base = liveBase else { return }
        liveBase = nil
        guard base != project.editState else { return }
        history.record(base)
        didChange()
    }

    private func didChange() {
        validateSelection()
        pushPlan()
        scheduleSave()
    }

    private func validateSelection() {
        let ids = Set(project.tracks.flatMap { $0.clips.map(\.id) })
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        if !project.tracks.contains(where: { $0.id == selectedTrackID }) { selectedTrackID = project.tracks[0].id }
        if selection.isEmpty, panel == .speed || panel == .volume, targetClips.isEmpty { panel = nil }
    }

    func undo() {
        commitLive()
        guard let s = history.undo(project.editState) else { return }
        project.editState = s
        Haptics.tap()
        didChange()
    }

    func redo() {
        commitLive()
        guard let s = history.redo(project.editState) else { return }
        project.editState = s
        Haptics.tap()
        didChange()
    }

    func select(clip id: UUID?, extending: Bool = false) {
        guard let id else {
            if !selection.isEmpty { selection = [] }
            return
        }
        if extending || selectingMultiple {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = selection == [id] ? [] : [id]
        }
        if let at = project.locate(id) { selectedTrackID = project.tracks[at.track].id }
        Haptics.tick()
    }

    /// Tapping clips adds to the selection, for merging and group edits.
    @Published var selectingMultiple = false

    func split() {
        let ids = selection.isEmpty ? Set(track.clips.map(\.id)) : selection
        var made: [UUID] = []
        edit { made = $0.split(at: clock.frame, clipIDs: ids) }
        if made.isEmpty { say(L("Move the playhead over a clip to split it.")); return }
        selection = [made[0]]
        Haptics.thump()
    }

    func delete(ripple: Bool = false) {
        let ids = Set(targetClips.map(\.id))
        guard !ids.isEmpty else { say(L("Select a clip first.")); return }
        edit { $0.delete(ids, ripple: ripple) }
        selection = []
        Haptics.thump()
    }

    func copy() {
        guard !targetClips.isEmpty else { say(L("Select a clip first.")); return }
        clipboard = targetClips.sorted { $0.start < $1.start }
        Haptics.tap()
        say(L("Copied"))
    }

    func cut() {
        guard !targetClips.isEmpty else { say(L("Select a clip first.")); return }
        copy()
        delete()
    }

    func paste() {
        guard let first = clipboard.first else { return }
        let at = clock.frame, t = trackIndex
        var made: [UUID] = []
        edit { p in
            for c in clipboard {
                if let id = p.paste(c, track: t, at: at + c.start - first.start) { made.append(id) }
            }
        }
        selection = Set(made)
        Haptics.tap()
    }

    func duplicate() {
        let ids = targetClips.map(\.id)
        guard !ids.isEmpty else { say(L("Select a clip first.")); return }
        var made: [UUID] = []
        edit { p in made = ids.compactMap { p.duplicate($0) } }
        selection = Set(made)
        Haptics.tap()
    }

    func addTrack() {
        edit { $0.addTrack() }
        selectedTrackID = project.tracks.last!.id
        selection = []
        Haptics.tap()
    }

    func removeTrack() {
        let id = selectedTrackID
        edit { $0.removeTrack(id) }
        Haptics.thump()
    }

    /// Changes to the selected clips.
    func updateClips(live: Bool = true, _ change: @escaping (inout Clip) -> Void) {
        let ids = Set(targetClips.map(\.id))
        let apply: (inout Project) -> Void = { p in
            for id in ids { if let at = p.locate(id) { change(&p.tracks[at.track].clips[at.clip]) } }
        }
        if live { liveEdit(apply) } else { edit(apply) }
    }

    func setSpeed(_ speed: Double, pitch: Float, preservePitch: Bool) {
        let ids = targetClips.map(\.id)
        liveEditFromBase { p in for id in ids { p.setSpeed(id, speed: speed, pitch: pitch, preservePitch: preservePitch) } }
    }

    // MARK: Bindings for the panels

    func effect<T>(_ path: WritableKeyPath<TrackEffects, T>) -> Binding<T> {
        Binding(
            get: { self.track.effects[keyPath: path] },
            set: { v in
                let t = self.trackIndex
                self.liveEdit { $0.tracks[t].effects[keyPath: path] = v }
            }
        )
    }

    func setting<T>(_ path: WritableKeyPath<VoiceSettings, T>) -> Binding<T> {
        let full: WritableKeyPath<TrackEffects, VoiceSettings> = \.settings
        return effect(full.appending(path: path))
    }

    /// For toggles and pickers: every change is its own undo step.
    func committed<T>(_ b: Binding<T>) -> Binding<T> {
        Binding(get: { b.wrappedValue }, set: { b.wrappedValue = $0; self.commitLive(); Haptics.tick() })
    }

    func trackValue<T>(_ path: WritableKeyPath<Track, T>) -> Binding<T> {
        Binding(
            get: { self.track[keyPath: path] },
            set: { v in
                let t = self.trackIndex
                self.liveEdit { $0.tracks[t][keyPath: path] = v }
            }
        )
    }

    func master<T>(_ path: WritableKeyPath<MasterSettings, T>) -> Binding<T> {
        Binding(get: { self.project.master[keyPath: path] }, set: { v in self.liveEdit { $0.master[keyPath: path] = v } })
    }

    func apply(_ preset: VoicePreset) {
        let t = trackIndex
        edit { $0.tracks[t].effects.apply(preset) }
        Haptics.tap()
    }

    func setNoise(_ strength: Float) {
        let t = trackIndex
        edit { $0.tracks[t].effects.settings.noise.strength = strength; $0.tracks[t].effects.noiseIsFromPreset = false }
        Haptics.tick()
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard recording == nil else { return }
        guard hasContent else { say(L("Import or record audio first.")); return }
        commitLive()
        do {
            try session.activateForPlayback()
            let at = clock.frame >= project.duration - 480 ? 0 : clock.frame
            clock.set(frame: at)
            pushPlan()
            try engine.play(from: at)
            isPlaying = true
            clock.start()
            Haptics.tap()
        } catch { errorMessage = userMessage(for: error) }
    }

    func pause() {
        guard isPlaying else { return }
        clock.set(frame: min(engine.currentFrame, project.duration))
        engine.pause()
        isPlaying = false
        clock.stop()
        project.playhead = clock.frame
    }

    private func playbackFinished() {
        guard isPlaying else { return }
        isPlaying = false
        clock.stop()
        clock.set(frame: project.duration)
        project.playhead = clock.frame
    }

    func seek(to frame: Int) {
        let f = min(max(frame, 0), project.duration)
        clock.set(frame: f)
        project.playhead = f
        if isPlaying { try? engine.play(from: f) }
    }

    /// Jumps to the neighbouring clip edge.
    func jump(forward: Bool) {
        let points = Set(project.tracks.flatMap { $0.clips.flatMap { [$0.start, $0.end] } } + [0]).sorted()
        let now = clock.frame
        // While playing, "previous" needs some slack to get past the edge just crossed.
        let slack = isPlaying ? projectSampleRate / 2 : 0
        if let f = forward ? points.first(where: { $0 > now }) : points.last(where: { $0 < now - slack }) { seek(to: f) } else if !forward { seek(to: 0) }
        Haptics.tick()
    }

    private func tick() {
        if let rec = recording {
            if let e = recorder.error { stopRecording(); errorMessage = userMessage(for: e); return }
            var r = rec
            r.frames = recorder.frames
            r.peaks += recorder.peaks(from: rec.peaks.count)
            recording = r
            clock.set(frame: r.start + r.frames)
            let v = recorder.takeLevel()
            var l = PlaybackEngine.Levels()
            l.peakL = v; l.peakR = v; l.rmsL = v * 0.5; l.rmsR = v * 0.5
            l.clipped = v >= 0.999
            clock.feed(l)
        } else if isPlaying {
            clock.set(frame: min(engine.currentFrame, project.duration))
            clock.feed(engine.takeLevels())
        }
    }

    // MARK: Recording

    func toggleRecording() {
        if recording != nil { stopRecording() } else { Task { await startRecording() } }
    }

    private func startRecording() async {
        pause()
        guard await AudioSession.requestMicrophone() else { errorMessage = userMessage(for: MawjaError.microphoneDenied); return }
        guard recording == nil, !closed else { return }
        commitLive()
        let start = clock.frame
        do {
            engine.stopEngine()
            try session.activateForRecording()
            // Record on the current track when nothing follows the playhead, otherwise on a free one.
            var t = trackIndex
            if project.tracks[t].end > start {
                if let free = project.tracks.firstIndex(where: { $0.end <= start }) { t = free } else {
                    edit { $0.addTrack() }
                    t = project.tracks.count - 1
                }
            }
            selectedTrackID = project.tracks[t].id
            selection = []
            panel = nil
            let id = UUID()
            let name = L("Recording %d", project.assets.count + 1)
            try store.writeJournal(RecordingJournal(assetID: id, name: name, trackID: project.tracks[t].id, start: start, channels: 1), project: project.id)
            saveNow()
            try recorder.start(url: assetURL(id))
            if session.hasHeadphones, project.duration > start { try engine.play(from: start) }
            recording = LiveRecording(assetID: id, track: t, start: start)
            recordingName = name
            UIApplication.shared.isIdleTimerDisabled = true
            clock.start()
            Haptics.thump()
        } catch {
            store.clearJournal(project: project.id)
            errorMessage = userMessage(for: error)
        }
    }

    private var recordingName = ""

    func stopRecording() {
        guard let rec = recording else { return }
        let monitorStart = engine.isPlaying ? engine.startHostTime : nil
        let take = recorder.stop()
        engine.stopEngine()
        recording = nil
        clock.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        guard let take else { store.clearJournal(project: project.id); return }

        try? take.peaks.save(to: store.peaksURL(project.id, rec.assetID))
        peaks[rec.assetID] = take.peaks
        let asset = AudioAsset(id: rec.assetID, name: recordingName, frames: take.frames, channels: take.channels)
        // When singing along to other tracks, line the take up with what was heard.
        var lead = 0
        if let monitorStart, take.startHostTime > 0 {
            let seconds = AVAudioTime.seconds(from: take.startHostTime, to: monitorStart) + session.roundTripLatency
            lead = min(max(0, Int(seconds * Double(projectSampleRate))), take.frames / 2)
        }
        let t = min(rec.track, project.tracks.count - 1)
        var id = UUID()
        edit { p in
            id = p.insert(asset, track: t, at: rec.start)
            if lead > 0, let at = p.locate(id) {
                p.tracks[at.track].clips[at.clip].sourceStart = lead
                p.tracks[at.track].clips[at.clip].sourceLength -= lead
            }
        }
        store.clearJournal(project: project.id)
        saveNow()
        selection = [id]
        clock.set(frame: project.clip(id)?.end ?? rec.start)
        Haptics.success()
    }

    // MARK: Session events

    private func handle(_ e: AudioSession.Event) {
        switch e {
        case .interruptionBegan:
            resumeAfterInterruption = isPlaying
            if recording != nil {
                stopRecording()
                toast = L("Recording was interrupted and has been saved.")
            }
            pause()
        case .interruptionEnded(let shouldResume):
            if shouldResume && resumeAfterInterruption { play() }
            resumeAfterInterruption = false
        case .outputLost:
            // Headphones were unplugged: never continue on the speaker unasked.
            pause()
        case .configurationChanged:
            if recording != nil {
                do { try recorder.startInput() } catch { stopRecording(); errorMessage = userMessage(for: error) }
            } else if isPlaying {
                let at = clock.frame
                do { try engine.restartEngine(); try engine.play(from: at) } catch { pause() }
            }
        case .servicesReset:
            if recording != nil { stopRecording() }
            pause()
        }
    }

    // MARK: Background jobs

    /// Runs heavy work off the main thread with a progress overlay and cancellation.
    private func run<T: Sendable>(_ title: String, _ work: @escaping @Sendable (_ progress: @escaping @Sendable (Double) -> Void, _ flag: CancelFlag) async throws -> T,
                                  then: @escaping (T) -> Void) {
        guard job == nil else { return }
        commitLive()
        let j = BusyJob(title: title)
        job = j
        let throttle = ProgressThrottle()
        let progress: @Sendable (Double) -> Void = { v in
            guard throttle.shouldReport(v) else { return }
            Task { @MainActor in j.progress = v }
        }
        let flag = j.flag
        // Lets a running export finish when the user leaves the app for a moment.
        let background = UIApplication.shared.beginBackgroundTask { flag.set() }
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<T, Error> in
                do { return .success(try await work(progress, flag)) } catch { return .failure(error) }
            }.value
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.endBackgroundTask(background)
            job = nil
            guard !closed else { return }
            switch result {
            case .success(let v): then(v)
            case .failure(let e):
                if (e as? MawjaError) == .cancelled { return }
                errorMessage = userMessage(for: e)
                Haptics.failure()
            }
        }
    }

    func cancelJob() { job?.flag.set() }

    private struct Imported: Sendable { var asset: AudioAsset; var peaks: WaveformPeaks }
    private struct ImportFailure: Sendable { var file: String; var error: Error }
    private struct ImportOutcome: Sendable { var items: [Imported]; var failures: [ImportFailure] }

    /// Imports files one after another onto the current track, starting at the playhead.
    func importFiles(_ urls: [URL], deleteAfterwards: Bool = false) {
        guard !urls.isEmpty else { return }
        pause()
        let store = self.store, pid = project.id
        run(L("Importing")) { progress, flag -> ImportOutcome in
            var out = ImportOutcome(items: [], failures: [])
            for (i, url) in urls.enumerated() {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    if deleteAfterwards { try? FileManager.default.removeItem(at: url) }
                }
                let id = UUID()
                do {
                    let r = try await MediaImporter.decode(url, to: store.pcmURL(pid, id),
                                                           progress: { progress((Double(i) + $0) / Double(urls.count)) }, isCancelled: { flag.isSet })
                    try r.peaks.save(to: store.peaksURL(pid, id))
                    var original: String?
                    if !r.isVideo {
                        let name = "\(id.uuidString).\(url.pathExtension.lowercased())"
                        try FileManager.default.copyItem(at: url, to: store.mediaFolder(pid).appendingPathComponent(name))
                        original = name
                    }
                    let name = url.deletingPathExtension().lastPathComponent
                    out.items.append(Imported(asset: AudioAsset(id: id, name: name, frames: r.frames, channels: r.channels, originalFile: original), peaks: r.peaks))
                } catch let e as MawjaError where e == .cancelled {
                    throw e
                } catch {
                    out.failures.append(ImportFailure(file: url.lastPathComponent, error: error))
                }
            }
            return out
        } then: { [weak self] out in
            guard let self else { return }
            for i in out.items { self.peaks[i.asset.id] = i.peaks }
            let t = self.trackIndex
            var at = self.clock.frame
            var ids: [UUID] = []
            if !out.items.isEmpty {
                self.edit { p in
                    for i in out.items {
                        let id = p.insert(i.asset, track: t, at: at)
                        at = p.clip(id)!.end
                        ids.append(id)
                    }
                }
                self.selection = ids.count == 1 ? Set(ids) : []
                self.saveNow()
                Haptics.success()
            }
            if !out.failures.isEmpty { self.errorMessage = L("Could not import: %@", out.failures.map { "\($0.file)\n\(userMessage(for: $0.error))" }.joined(separator: "\n\n")) }
        }
    }

    func reportImportError(_ error: Error) { errorMessage = userMessage(for: error) }

    /// Loads overviews, rebuilding whatever is missing from the originals.
    private func prepareAssets() {
        let store = self.store, pid = project.id, assets = project.assets
        Task {
            for a in assets {
                let loaded = await Task.detached(priority: .utility) { () -> WaveformPeaks? in
                    let pcm = store.pcmURL(pid, a.id), overview = store.peaksURL(pid, a.id)
                    if !FileManager.default.fileExists(atPath: pcm.path) {
                        guard let f = a.originalFile,
                              let r = try? await MediaImporter.decode(store.mediaFolder(pid).appendingPathComponent(f), to: pcm) else { return nil }
                        try? r.peaks.save(to: overview)
                        return r.peaks
                    }
                    if let p = WaveformPeaks.load(from: overview) { return p }
                    guard let p = try? WaveformPeaks.scan(url: pcm, channels: a.channels) else { return nil }
                    try? p.save(to: overview)
                    return p
                }.value
                if let loaded { peaks[a.id] = loaded } else { errorMessage = L("Audio of \"%@\" is missing.", a.name) }
            }
        }
    }

    // MARK: Processing

    func mergeSelection() {
        let clips = project.tracks.flatMap(\.clips).filter { selection.contains($0.id) }
        guard clips.count > 1, let at = project.locate(clips[0].id) else { say(L("Select two or more clips to merge.")); return }
        guard clips.allSatisfy({ project.locate($0.id)?.track == at.track }) else { say(L("Clips must be on the same track to merge.")); return }
        let ids = selection
        var joined: UUID?
        edit { joined = $0.joinIfContiguous(ids) }
        selectingMultiple = false
        if let joined { selection = [joined]; Haptics.success(); return }

        let store = self.store, pid = project.id, assets = project.assets, id = UUID(), t = at.track
        let start = clips.map(\.start).min()!, name = clips.min { $0.start < $1.start }!.name
        run(L("Merging")) { progress, flag -> Imported in
            let r = try ProjectExporter.bounce(clips: clips, assets: assets, assetURL: { store.pcmURL(pid, $0) }, to: store.pcmURL(pid, id),
                                               progress: progress, isCancelled: { flag.isSet })
            try r.peaks.save(to: store.peaksURL(pid, id))
            return Imported(asset: AudioAsset(id: id, name: name, frames: r.frames, channels: r.channels), peaks: r.peaks)
        } then: { [weak self] m in
            guard let self else { return }
            self.peaks[id] = m.peaks
            var new = UUID()
            self.edit { new = $0.replace(ids, track: t, with: m.asset, at: start) }
            self.selection = [new]
            Haptics.success()
        }
    }

    func removeSilence(_ options: SilenceOptions) {
        let clips = selection.isEmpty ? track.clips : targetClips
        guard !clips.isEmpty else { say(L("Select a clip first.")); return }
        let store = self.store, pid = project.id, assets = project.assets
        run(L("Finding silence")) { progress, flag -> [UUID: [Range<Int>]] in
            var found: [UUID: [Range<Int>]] = [:]
            for (i, c) in clips.enumerated() {
                guard let a = assets.first(where: { $0.id == c.assetID }) else { continue }
                let reader = try PCMReader(url: store.pcmURL(pid, a.id), channels: a.channels)
                found[c.id] = try SilenceDetector.detect(reader, range: c.sourceStart..<(c.sourceStart + c.sourceLength), options: options, isCancelled: { flag.isSet })
                progress(Double(i + 1) / Double(clips.count))
            }
            return found
        } then: { [weak self] found in
            guard let self else { return }
            var removed = 0
            self.edit { p in for (id, ranges) in found { removed += p.removeSourceRanges(ranges, from: id) } }
            if removed > 0 {
                self.selection = []
                self.say(L("Removed %@ of silence.", TimeText.precise(removed)))
                Haptics.success()
            } else {
                self.say(L("No silent sections found."))
            }
        }
    }

    private func sources(for track: Track, in project: Project) -> [(url: URL, channels: Int, range: Range<Int>)] {
        track.clips.compactMap { c in
            project.asset(c.assetID).map { (store.pcmURL(project.id, $0.id), $0.channels, c.sourceStart..<(c.sourceStart + c.sourceLength)) }
        }
    }

    static let enhancePresetID = "studioEnhance"

    func studioEnhance(target: Float) {
        let inputs = sources(for: track, in: project).map { SendableSource(url: $0.url, channels: $0.channels, range: $0.range) }
        guard !inputs.isEmpty else { say(L("This track is empty.")); return }
        let t = trackIndex
        run(L("Analyzing your voice")) { progress, flag -> StudioEnhancement in
            progress(0.1)
            let src = try inputs.map { StudioEnhancer.Source(reader: try PCMReader(url: $0.url, channels: $0.channels), range: $0.range) }
            return try StudioEnhancer.enhance(src, targetLUFS: target, isCancelled: { flag.isSet })
        } then: { [weak self] e in
            guard let self else { return }
            guard e.report.speechDB > -70 else { self.say(L("The track is too quiet to analyze.")); return }
            self.enhancementReport = e.report
            self.edit { p in
                p.tracks[t].effects = TrackEffects()
                p.tracks[t].effects.settings = e.settings
                p.tracks[t].effects.presetID = Self.enhancePresetID
            }
            Haptics.success()
        }
    }

    private struct SendableSource: Sendable { var url: URL; var channels: Int; var range: Range<Int> }

    func setNormalize(_ on: Bool, target: Float) {
        guard on else { edit { $0.master.normalize = false }; return }
        guard hasContent else { say(L("Import or record audio first.")); return }
        let plan = makePlan(normalize: false)
        run(L("Measuring loudness")) { progress, flag -> Float? in
            try LoudnessAnalysis.measure(plan: plan, progress: progress, isCancelled: { flag.isSet }).lufs
        } then: { [weak self] lufs in
            guard let self else { return }
            self.measuredLUFS = lufs
            self.edit {
                $0.master.normalize = true
                $0.master.targetLUFS = target
                $0.master.normalizeGainDB = LoudnessAnalysis.normalizationGain(lufs: lufs, target: target)
            }
            Haptics.success()
        }
    }

    // MARK: Export

    func export(_ options: ExportOptions, name: String) {
        pause()
        commitLive()
        exportedFile = nil
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? project.name : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(safe).appendingPathExtension(options.format.fileExtension)
        let snapshot = project, store = self.store
        run(L("Exporting")) { progress, flag -> (URL, Float?) in
            var p = snapshot
            var gain: Float?
            let locate: (UUID) -> URL = { store.pcmURL(p.id, $0) }
            if p.master.normalize {
                // Edits since the last measurement may have changed the loudness.
                let m = try LoudnessAnalysis.measure(plan: RenderPlan(project: p, includeNormalization: false, assetURL: locate),
                                                     progress: { progress($0 * 0.45) }, isCancelled: { flag.isSet })
                gain = LoudnessAnalysis.normalizationGain(lufs: m.lufs, target: p.master.targetLUFS)
                p.master.normalizeGainDB = gain!
            }
            let base = p.master.normalize ? 0.45 : 0
            try ExportService.export(plan: RenderPlan(project: p, assetURL: locate), options: options, title: title, to: url,
                                     progress: { progress(base + $0 * (1 - base)) }, isCancelled: { flag.isSet })
            return (url, gain)
        } then: { [weak self] result in
            guard let self else { return }
            if let g = result.1, abs(g - self.project.master.normalizeGainDB) > 0.05 {
                // Keep the preview identical to the file that was just written.
                self.project.master.normalizeGainDB = g
                self.didChange()
            }
            self.exportedFile = result.0
            Haptics.success()
        }
    }

    func clearExport() {
        if let f = exportedFile { try? FileManager.default.removeItem(at: f) }
        exportedFile = nil
    }

    // MARK: Persistence

    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        project.name = n
        scheduleSave()
    }

    func setZoom(_ pixelsPerSecond: Double) { project.pixelsPerSecond = min(max(pixelsPerSecond, 0.5), 1200) }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        project.playhead = recording?.start ?? clock.frame
        project.modifiedAt = Date()
        do { try store.save(project) } catch { errorMessage = userMessage(for: error) }
    }

    func close() {
        guard !closed else { return }
        if recording != nil { stopRecording() }
        cancelJob()
        pause()
        commitLive()
        saveNow()
        closed = true
        engine.shutdown()
        session.deactivate()
        clearExport()
    }

    func say(_ message: String) { toast = message }
}

/// Limits progress updates to about one per percent.
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0
    func shouldReport(_ v: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard v >= 1 || v - last >= 0.01 || v < last else { return false }
        last = v
        return true
    }
}
