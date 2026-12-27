import MawjaCore
import MawjaMedia
import SwiftUI

struct ExportView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var format = ExportFormat.m4a
    @AppStorage("exportRate") private var sampleRate = 48_000
    @AppStorage("exportBits") private var bitDepth = 24
    @AppStorage("exportBitrate") private var bitrate = 256
    @AppStorage("exportMono") private var mono = false
    @State private var name = ""
    @State private var showShare = false
    @State private var showSave = false

    private var options: ExportOptions {
        let rate = format.sampleRates.contains(sampleRate) ? sampleRate : 48_000
        return ExportOptions(format: format, sampleRate: rate, bitDepth: bitDepth, bitrateKbps: bitrates.contains(bitrate) ? bitrate : (bitrates.last ?? 256), mono: mono)
    }

    /// Only bitrates the encoder really supports for the current configuration.
    private var bitrates: [Int] {
        let all = [96, 128, 192, 256, 320]
        guard format == .m4a else { return all }
        let rate = format.sampleRates.contains(sampleRate) ? sampleRate : 48_000
        let allowed = AppleEncoder.aacBitrates(sampleRate: rate, mono: mono)
        return allowed.isEmpty ? all : all.filter(allowed.contains)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                if let file = model.exportedFile {
                    done(file)
                } else if let job = model.job {
                    JobProgress(job: job, cancel: model.cancelJob).padding(40)
                } else {
                    form
                }
            }
            .navigationTitle(L("Export"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Close")) { model.cancelJob(); dismiss() }
                }
            }
        }
        .foregroundColor(Theme.text)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model.job != nil)
        .onAppear { name = model.project.name }
        .alert(L("Something went wrong"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("OK")) {}
        } message: { Text(model.errorMessage ?? "") }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: L("File name"), symbol: "textformat") {
                    TextField(L("Name"), text: $name)
                        .padding(12)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityIdentifier("exportName")
                }
                Card(title: L("Format"), symbol: "doc.fill") {
                    HStack(spacing: 8) {
                        ForEach(ExportFormat.allCases) { f in
                            Chip(title: f.rawValue.uppercased(), selected: format == f) { format = f; Haptics.tick() }
                        }
                    }
                }
                Card(title: L("Quality"), symbol: "dial.high.fill") {
                    if format.isLossless {
                        HStack(spacing: 8) {
                            ForEach([16, 24], id: \.self) { b in Chip(title: L("%d-bit", b), selected: bitDepth == b) { bitDepth = b; Haptics.tick() } }
                        }
                    } else {
                        HStack(spacing: 6) {
                            ForEach(bitrates, id: \.self) { b in Chip(title: "\(b)", selected: options.bitrateKbps == b) { bitrate = b; Haptics.tick() } }
                        }
                        Text("kbps").font(.caption).foregroundColor(Theme.secondaryText)
                    }
                    HStack(spacing: 8) {
                        ForEach(format.sampleRates, id: \.self) { r in
                            Chip(title: r == 44_100 ? "44.1 kHz" : "\(r / 1000) kHz", selected: options.sampleRate == r) { sampleRate = r; Haptics.tick() }
                        }
                    }
                    HStack(spacing: 8) {
                        Chip(title: L("Stereo"), selected: !mono) { mono = false; Haptics.tick() }
                        Chip(title: L("Mono"), selected: mono) { mono = true; Haptics.tick() }
                    }
                }
                LoudnessCard(model: model)
                HStack {
                    Text(L("Estimated size"))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(options.estimatedBytes(seconds: Double(model.project.duration) / Double(projectSampleRate))), countStyle: .file))
                        .environment(\.layoutDirection, .leftToRight)
                }
                .font(.subheadline)
                .foregroundColor(Theme.secondaryText)
                PrimaryButton(title: L("Export"), symbol: "square.and.arrow.up") { model.export(options, name: name) }
                    .accessibilityIdentifier("startExport")
            }
            .padding(16)
        }
    }

    private func done(_ file: URL) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundColor(Theme.accent)
            Text(L("Your audio is ready")).font(.title2.weight(.bold))
            Text(file.lastPathComponent).foregroundColor(Theme.secondaryText).multilineTextAlignment(.center)
            PrimaryButton(title: L("Share"), symbol: "square.and.arrow.up") { showShare = true }.accessibilityIdentifier("share")
            PrimaryButton(title: L("Save to Files"), symbol: "folder.fill") { showSave = true }.accessibilityIdentifier("saveToFiles")
            Button(L("Export again")) { model.clearExport() }
        }
        .padding(28)
        .sheet(isPresented: $showShare) { ActivityView(url: file).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showSave) { SaveToFilesView(url: file) }
    }
}

struct LoudnessCard: View {
    @ObservedObject var model: EditorModel
    private let targets: [(name: String, lufs: Float)] = [("Podcast", -16), ("Reels / Shorts", -14), ("Broadcast", -23)]

    var body: some View {
        Card(title: L("Loudness normalization"), symbol: "waveform.badge.plus",
             isOn: Binding(get: { model.project.master.normalize }, set: { model.setNormalize($0, target: model.project.master.targetLUFS) })) {
            HStack(spacing: 8) {
                ForEach(targets, id: \.lufs) { t in
                    Chip(title: L(t.name), selected: model.project.master.targetLUFS == t.lufs) { model.setNormalize(true, target: t.lufs) }
                }
            }
            HStack {
                Text(L("Target"))
                Spacer()
                Text(String(format: "%.0f LUFS  (%+.1f dB)", model.project.master.targetLUFS, model.project.master.normalizeGainDB)).environment(\.layoutDirection, .leftToRight)
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(Theme.secondaryText)
        }
    }
}
