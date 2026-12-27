import MawjaCore
import MawjaMedia
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @StateObject private var model: EditorModel
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var renaming = false
    @State private var newName = ""
    @State private var showExport = false
    @State private var showImportChoice = false
    @State private var showFiles = false
    @State private var showPhotos = false
    @State private var pickedVideos: [PhotosPickerItem] = []
    @State private var pickedFiles: [URL] = []

    init(project: Project, store: ProjectStore) {
        _model = StateObject(wrappedValue: EditorModel(project: project, store: store))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                HStack(spacing: 10) {
                    OverviewWaveform(model: model)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    LevelMeter(clock: model.clock)
                }
                .frame(minHeight: 70, maxHeight: 130)
                .padding(.horizontal, 14)
                timeRow
                TimelineView(model: model, clock: model.clock)
                    .frame(maxHeight: .infinity)
                TransportBar(model: model)
                EditorToolbar(model: model, onImport: { showImportChoice = true })
            }
            if let panel = model.panel {
                BottomPanel(model: model, panel: panel)
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }
            ToastView(text: $model.toast).zIndex(2)
            if let job = model.job { BusyOverlay(job: job, cancel: model.cancelJob).zIndex(3) }
        }
        .foregroundColor(Theme.text)
        .animation(Theme.spring, value: model.panel)
        .animation(.easeOut(duration: 0.2), value: model.job?.id)
        .statusBarHidden(false)
        .confirmationDialog(L("Import"), isPresented: $showImportChoice) {
            Button(L("Files")) { showFiles = true }
            Button(L("Video from Photos")) { showPhotos = true }
            Button(L("Cancel"), role: .cancel) {}
        }
        // Importing starts once the picker is gone; an alert raised while it still closes would be dropped.
        .sheet(isPresented: $showFiles, onDismiss: importPickedFiles) {
            FilePicker { urls in
                pickedFiles = urls
                showFiles = false
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotos, selection: $pickedVideos, maxSelectionCount: 5, matching: .videos)
        .onChange(of: pickedVideos) { items in
            guard !items.isEmpty else { return }
            pickedVideos = []
            Task { await importVideos(items) }
        }
        .sheet(isPresented: $showExport, onDismiss: model.clearExport) {
            ExportView(model: model)
                .environment(\.layoutDirection, LanguageManager.shared.layoutDirection)
        }
        .alert(L("Rename"), isPresented: $renaming) {
            TextField(L("Name"), text: $newName)
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Save")) { model.rename(newName) }
        }
        .alert(L("Something went wrong"), isPresented: Binding(get: { model.errorMessage != nil && !showExport }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("OK")) {}
        } message: { Text(model.errorMessage ?? "") }
        .onChange(of: scenePhase) { phase in if phase != .active { model.saveNow() } }
        .onDisappear { model.close() }
    }

    private func importPickedFiles() {
        let urls = pickedFiles
        pickedFiles = []
        model.importFiles(urls, deleteAfterwards: true)
    }

    private func importVideos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        for i in items {
            do {
                if let movie = try await i.loadTransferable(type: PickedMovie.self) { urls.append(movie.url) }
            } catch { model.reportImportError(error) }
        }
        model.importFiles(urls, deleteAfterwards: true)
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                model.close()
                dismiss()
            } label: {
                Image(systemName: "chevron.backward").font(.headline).frame(width: 44, height: 44)
            }
            .accessibilityLabel(L("Back"))
            .accessibilityIdentifier("back")
            Button {
                newName = model.project.name
                renaming = true
            } label: {
                HStack(spacing: 5) {
                    Text(model.project.name).font(.headline).lineLimit(1)
                    Image(systemName: "pencil").font(.caption).foregroundColor(Theme.secondaryText)
                }
            }
            .accessibilityHint(L("Rename"))
            Spacer(minLength: 4)
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward").frame(width: 40, height: 44) }
                .disabled(!model.history.canUndo)
                .opacity(model.history.canUndo ? 1 : 0.3)
                .accessibilityLabel(L("Undo"))
                .accessibilityIdentifier("undo")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward").frame(width: 40, height: 44) }
                .disabled(!model.history.canRedo)
                .opacity(model.history.canRedo ? 1 : 0.3)
                .accessibilityLabel(L("Redo"))
                .accessibilityIdentifier("redo")
            Button {
                guard model.hasContent else { model.say(L("Import or record audio first.")); return }
                model.pause()
                model.panel = nil
                showExport = true
            } label: {
                Text(L("Export"))
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule())
                    .foregroundColor(.black)
            }
            .accessibilityIdentifier("export")
        }
        .buttonStyle(PressStyle())
        .disabled(model.recording != nil)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    private var timeRow: some View {
        HStack {
            TimeDisplay(clock: model.clock, duration: model.duration)
            Spacer()
            Button { model.panel = .track } label: {
                HStack(spacing: 5) {
                    Circle().fill(Color(uiColor: Theme.trackColor(model.trackIndex))).frame(width: 8, height: 8)
                    Text(L("Track %@", model.track.name)).font(.caption.weight(.semibold)).lineLimit(1)
                    if model.track.isMuted { Image(systemName: "speaker.slash.fill").font(.caption2) }
                    Image(systemName: "slider.horizontal.3").font(.caption2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surface, in: Capsule())
            }
            .accessibilityIdentifier("trackSettings")
            Button(action: model.addTrack) {
                Image(systemName: "plus").font(.caption.weight(.bold)).frame(width: 30, height: 28).background(Theme.surface, in: Capsule())
            }
            .accessibilityLabel(L("Add track"))
        }
        .buttonStyle(PressStyle())
        .disabled(model.recording != nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Copies a picked movie into our container; the system deletes the original right afterwards.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(received.file.deletingPathExtension().lastPathComponent).appendingPathExtension(ext)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

struct TransportBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 26) {
            button("backward.end.fill", L("Previous")) { model.jump(forward: false) }
            Button(action: model.togglePlay) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .bold))
                    .frame(width: 58, height: 58)
                    .background(Theme.text, in: Circle())
                    .foregroundColor(.black)
            }
            .accessibilityLabel(model.isPlaying ? L("Pause") : L("Play"))
            .accessibilityIdentifier("play")
            .disabled(model.recording != nil)
            button("forward.end.fill", L("Next")) { model.jump(forward: true) }
            Button(action: model.toggleRecording) {
                ZStack {
                    Circle().stroke(Theme.text.opacity(0.85), lineWidth: 3).frame(width: 52, height: 52)
                    RoundedRectangle(cornerRadius: model.recording == nil ? 20 : 6, style: .continuous)
                        .fill(Theme.record)
                        .frame(width: model.recording == nil ? 40 : 22, height: model.recording == nil ? 40 : 22)
                }
                .animation(Theme.spring, value: model.recording == nil)
            }
            .accessibilityLabel(model.recording == nil ? L("Record") : L("Stop recording"))
            .accessibilityIdentifier("record")
        }
        .buttonStyle(PressStyle())
        // Transport controls keep their order in right-to-left layouts.
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3).frame(width: 48, height: 48) }
            .accessibilityLabel(label)
            .disabled(model.recording != nil)
            .opacity(model.recording == nil ? 1 : 0.35)
    }
}

struct EditorToolbar: View {
    @ObservedObject var model: EditorModel
    let onImport: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ToolButton(title: L("Import"), symbol: "square.and.arrow.down", action: onImport).accessibilityIdentifier("tool.import")
                panel(.edit, L("Edit"), "scissors")
                ToolButton(title: L("Split"), symbol: "square.split.2x1", action: model.split).accessibilityIdentifier("tool.split")
                panel(.volume, L("Volume"), "speaker.wave.2.fill")
                panel(.enhance, L("Enhance"), "wand.and.stars", tint: Theme.accent)
                panel(.noise, L("Denoise"), "wind")
                panel(.filters, L("Filters"), "person.wave.2.fill")
                panel(.equalizer, L("Equalizer"), "slider.vertical.3")
                panel(.effects, L("Effects"), "sparkles")
                panel(.speed, L("Speed"), "speedometer")
                ToolButton(title: L("Delete"), symbol: "trash", tint: Theme.record) { model.delete() }.accessibilityIdentifier("tool.delete")
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 8)
        .background(Theme.surface.ignoresSafeArea(edges: .bottom))
        .disabled(model.recording != nil)
        .opacity(model.recording == nil ? 1 : 0.4)
    }

    private func panel(_ p: EditorPanel, _ title: String, _ symbol: String, tint: Color = Theme.text) -> some View {
        ToolButton(title: title, symbol: symbol, tint: tint, active: model.panel == p) {
            if p == .volume || p == .speed, model.targetClips.isEmpty {
                model.say(L("Select a clip first."))
                return
            }
            Haptics.tap()
            model.panel = p
        }
        .accessibilityIdentifier("tool.\(p.rawValue)")
    }
}

/// Expandable sheet that covers the lower controls but leaves the timeline usable.
struct BottomPanel: View {
    @ObservedObject var model: EditorModel
    let panel: EditorPanel
    @State private var expanded = false
    @GestureState private var drag: CGFloat = 0

    private var title: String {
        switch panel {
        case .edit: return L("Edit")
        case .volume: return L("Volume")
        case .enhance: return L("Studio Enhance")
        case .noise: return L("Noise reduction")
        case .filters: return L("Voice filters")
        case .equalizer: return L("Equalizer")
        case .effects: return L("Effects")
        case .speed: return L("Speed & pitch")
        case .track: return L("Track %@", model.track.name)
        }
    }

    /// Panels that change the track's sound offer the comparison button.
    private var comparable: Bool { [.enhance, .noise, .filters, .equalizer, .effects].contains(panel) }

    var body: some View {
        GeometryReader { g in
            let compact = min(350, g.size.height * 0.52), full = g.size.height * 0.82
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Capsule().fill(Theme.secondaryText.opacity(0.5)).frame(width: 38, height: 5)
                    HStack(spacing: 10) {
                        Text(title).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                        if comparable { compareButton }
                        Button(action: model.togglePlay) {
                            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 38, height: 38).background(Theme.raised, in: Circle())
                        }
                        .accessibilityLabel(model.isPlaying ? L("Pause") : L("Play"))
                        Button(action: dismiss) {
                            Image(systemName: "checkmark").font(.headline).frame(width: 38, height: 38).background(Theme.accent, in: Circle()).foregroundColor(.black)
                        }
                        .accessibilityLabel(L("Done"))
                        .accessibilityIdentifier("panel.done")
                    }
                    .buttonStyle(PressStyle())
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .updating($drag) { v, s, _ in s = v.translation.height }
                        .onEnded { v in
                            let d = v.predictedEndTranslation.height
                            if d < -60 { expanded = true } else if d > 60 { if expanded { expanded = false } else { dismiss() } }
                        }
                )
                ScrollView {
                    content
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
            }
            .frame(height: max(180, min(full, (expanded ? full : compact) - drag)))
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Theme.surface)
                    .shadow(color: .black.opacity(0.5), radius: 18, y: -4)
                    .ignoresSafeArea(edges: .bottom)
            )
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(Theme.spring, value: expanded)
            .animation(.interactiveSpring(), value: drag)
        }
    }

    private func dismiss() {
        model.commitLive()
        model.compareOriginal = false
        model.selectingMultiple = false
        model.panel = nil
        Haptics.tap()
    }

    private var compareButton: some View {
        Button {
            model.compareOriginal.toggle()
            Haptics.tick()
        } label: {
            Text(model.compareOriginal ? L("Before") : L("After"))
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(model.compareOriginal ? Theme.warning : Theme.raised, in: Capsule())
                .foregroundColor(model.compareOriginal ? .black : Theme.text)
        }
        .accessibilityLabel(L("Before/After"))
        .accessibilityIdentifier("compare")
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .edit: EditPanel(model: model)
        case .volume: VolumePanel(model: model)
        case .enhance: EnhancePanel(model: model)
        case .noise: NoisePanel(model: model)
        case .filters: FiltersPanel(model: model)
        case .equalizer: EqualizerPanel(model: model)
        case .effects: EffectsPanel(model: model)
        case .speed: SpeedPanel(model: model)
        case .track: TrackPanel(model: model)
        }
    }
}

struct ToastView: View {
    @Binding var text: String?

    var body: some View {
        VStack {
            if let text {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        if !Task.isCancelled { self.text = nil }
                    }
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .animation(Theme.spring, value: text)
        .allowsHitTesting(false)
    }
}

struct BusyOverlay: View {
    @ObservedObject var job: BusyJob
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            JobProgress(job: job, cancel: cancel)
                .padding(24)
                .frame(maxWidth: 300)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .transition(.opacity)
    }
}

struct JobProgress: View {
    @ObservedObject var job: BusyJob
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(job.title).font(.headline)
            ProgressView(value: min(max(job.progress, 0), 1))
            Text(ValueText.percent(Float(job.progress))).font(.title2.monospacedDigit().weight(.bold))
            Button(L("Cancel"), role: .cancel, action: cancel).foregroundColor(Theme.record)
        }
    }
}
