import MawjaCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SliderRow: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var step: Float?
    let format: (Float) -> String
    /// Double tapping the value returns to this.
    var reset: Float?
    let onCommit: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline).foregroundColor(Theme.secondaryText)
                Spacer()
                Text(format(value))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundColor(Theme.text)
                    .environment(\.layoutDirection, .leftToRight)
                    .onTapGesture(count: 2) {
                        guard let reset else { return }
                        value = reset
                        onCommit()
                        Haptics.tick()
                    }
            }
            Group {
                if let step {
                    Slider(value: $value, in: range, step: step) { editing in if !editing { onCommit() } }
                } else {
                    Slider(value: $value, in: range) { editing in if !editing { onCommit() } }
                }
            }
            .accessibilityLabel(title)
            .accessibilityValue(format(value))
        }
    }
}

enum ValueText {
    static func db(_ v: Float) -> String { String(format: "%+.1f dB", v) }
    static func dbPlain(_ v: Float) -> String { String(format: "%.0f dB", v) }
    static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }
    static func hz(_ v: Float) -> String { v >= 1000 ? String(format: "%.1f kHz", v / 1000) : String(format: "%.0f Hz", v) }
    static func ms(_ v: Float) -> String { String(format: "%.0f ms", v) }
    static func semitones(_ v: Float) -> String { String(format: "%+.1f st", v) }
    static func ratio(_ v: Float) -> String { String(format: "%.1f:1", v) }
}

/// Rounded card with an optional switch in its header.
struct Card<Content: View>: View {
    let title: String
    var symbol: String?
    var isOn: Binding<Bool>?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).foregroundColor(Theme.accent) }
                Text(title).font(.headline)
                Spacer()
                if let isOn { Toggle("", isOn: isOn).labelsHidden().accessibilityLabel(title) }
            }
            if isOn?.wrappedValue ?? true { content() }
        }
        .padding(14)
        .background(Theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(Theme.spring, value: isOn?.wrappedValue)
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal, 6)
                .background(selected ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundColor(selected ? .black : Theme.text)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PrimaryButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundColor(.black)
        }
        .buttonStyle(PressStyle())
    }
}

/// Icon over label, used in the toolbar and the edit grid.
struct ToolButton: View {
    let title: String
    let symbol: String
    var tint: Color = Theme.text
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(height: 24)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(active ? Theme.accent : tint)
            .frame(width: 66, height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
    }
}

/// Stereo peak/RMS meter with clip indicator, always reading bottom to top.
struct LevelMeter: View {
    @ObservedObject var clock: PlaybackClock

    private func position(_ gain: Float) -> CGFloat {
        CGFloat(min(max((20 * log10f(max(gain, 1e-6)) + 54) / 54, 0), 1))
    }

    var body: some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(clock.clipping ? Theme.record : Theme.raised)
                .frame(width: 18, height: 5)
                .accessibilityLabel(clock.clipping ? L("Clipping") : L("No clipping"))
            HStack(spacing: 3) {
                bar(peak: clock.levels.peakL, rms: clock.levels.rmsL)
                bar(peak: clock.levels.peakR, rms: clock.levels.rmsR)
            }
        }
        .frame(width: 18)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Level"))
    }

    private func bar(peak: Float, rms: Float) -> some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.raised)
                LinearGradient(colors: [Theme.accent, Theme.accent, Theme.warning, Theme.record], startPoint: .bottom, endPoint: .top)
                    .mask(alignment: .bottom) {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Rectangle().frame(height: g.size.height * position(rms))
                        }
                    }
                    .clipShape(Capsule())
                Rectangle()
                    .fill(Theme.text)
                    .frame(height: 1.5)
                    .offset(y: -g.size.height * position(peak))
                    .opacity(peak > 0.002 ? 1 : 0)
            }
        }
    }
}

/// The whole project as one waveform; drag anywhere to move the playhead.
struct OverviewWaveform: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Canvas { ctx, size in
                    let step: CGFloat = 4
                    let columns = Int(size.width / step)
                    guard model.duration > 0, columns > 0 else { return }
                    let values = Self.columns(columns, project: model.project, peaks: model.peaks, duration: model.duration)
                    var path = Path()
                    for (i, v) in values.enumerated() {
                        let h = max(2, CGFloat(min(v, 1)) * (size.height - 8))
                        path.addRoundedRect(in: CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: 2.5, height: h), cornerSize: CGSize(width: 1.2, height: 1.2))
                    }
                    ctx.fill(path, with: .linearGradient(Gradient(colors: [Theme.accent, Color(hex: 0x7C8CFF)]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                }
                OverviewPlayhead(clock: model.clock, duration: model.duration, width: g.size.width)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard model.recording == nil, model.duration > 0, g.size.width > 0 else { return }
                    model.pause()
                    model.seek(to: Int(Double(v.location.x / g.size.width) * Double(model.duration)))
                })
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(L("Waveform"))
        .accessibilityIdentifier("overview")
    }

    static func columns(_ n: Int, project: Project, peaks: [UUID: WaveformPeaks], duration: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        let solo = project.tracks.contains { $0.isSolo }
        let span = Double(duration) / Double(n)
        for t in project.tracks where solo ? t.isSolo : !t.isMuted {
            for c in t.clips {
                guard let p = peaks[c.assetID] else { continue }
                let gain = powf(10, (c.gainDB + t.gainDB) / 20)
                let first = min(n - 1, Int(Double(c.start) / span)), last = min(n - 1, Int(Double(c.end) / span))
                for i in first...max(first, last) {
                    let a = max(0, Double(i) * span - Double(c.start)), b = min(Double(c.length), Double(i + 1) * span - Double(c.start))
                    guard b > a else { continue }
                    let r = p.range(c.sourceStart + Int(a * c.speed), c.sourceStart + Int(b * c.speed))
                    out[i] = max(out[i], max(r.max, -r.min) * gain)
                }
            }
        }
        return out
    }
}

private struct OverviewPlayhead: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Int
    let width: CGFloat

    var body: some View {
        Capsule()
            .fill(Theme.text)
            .frame(width: 2)
            .shadow(color: Theme.accent.opacity(0.9), radius: 5)
            .offset(x: duration > 0 ? width * CGFloat(min(clock.frame, duration)) / CGFloat(duration) - 1 : 0)
    }
}

struct TimeDisplay: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(TimeText.precise(clock.frame)).foregroundColor(Theme.text).accessibilityIdentifier("currentTime")
            Text("/").foregroundColor(Theme.secondaryText)
            Text(TimeText.precise(duration)).foregroundColor(Theme.secondaryText).accessibilityIdentifier("totalTime")
        }
        .font(.system(size: 13, weight: .semibold, design: .monospaced))
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct SaveToFilesView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    func updateUIViewController(_ c: UIDocumentPickerViewController, context: Context) {}
}

/// Picks files as copies: the system downloads them from iCloud if necessary and puts them in our own
/// container. Opening in place needs permissions that re-signed (sideloaded) apps do not always get.
struct FilePicker: UIViewControllerRepresentable {
    /// Called with an empty list when the picker is cancelled.
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // `.data` keeps files selectable whose type the providing app did not declare as audio.
        let c = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .movie, .data], asCopy: true)
        c.allowsMultipleSelection = true
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: ([URL]) -> Void
        init(_ onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onPick([]) }
    }
}
