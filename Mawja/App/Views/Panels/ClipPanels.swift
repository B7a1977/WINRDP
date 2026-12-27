import MawjaCore
import SwiftUI

struct EditPanel: View {
    @ObservedObject var model: EditorModel
    @State private var automatic = true
    @State private var threshold: Float = -45
    @State private var minimum: Float = 0.6
    @State private var padding: Float = 0.15

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        VStack(spacing: 16) {
            LazyVGrid(columns: columns, spacing: 8) {
                tool(L("Split"), "square.split.2x1", action: model.split)
                tool(L("Copy"), "doc.on.doc", action: model.copy)
                tool(L("Cut"), "scissors", action: model.cut)
                tool(L("Paste"), "doc.on.clipboard", enabled: !model.clipboard.isEmpty, action: model.paste)
                tool(L("Duplicate"), "plus.square.on.square", action: model.duplicate)
                tool(L("Select multiple"), "checklist", active: model.selectingMultiple) { model.selectingMultiple.toggle(); Haptics.tick() }
                tool(L("Merge"), "arrow.triangle.merge", enabled: model.selection.count > 1, action: model.mergeSelection)
                tool(L("Delete & close gap"), "trash.slash", tint: Theme.record) { model.delete(ripple: true) }
            }
            Card(title: L("Remove silence"), symbol: "waveform.path.badge.minus") {
                Toggle(L("Detect level automatically"), isOn: $automatic).font(.subheadline)
                if !automatic {
                    SliderRow(title: L("Silence below"), value: $threshold, range: -70 ... -20, step: 1, format: ValueText.dbPlain, reset: -45) {}
                }
                SliderRow(title: L("Shortest pause to remove"), value: $minimum, range: 0.2...3, format: { String(format: "%.2f s", $0) }, reset: 0.6) {}
                SliderRow(title: L("Keep around speech"), value: $padding, range: 0...0.5, format: { String(format: "%.2f s", $0) }, reset: 0.15) {}
                PrimaryButton(title: L("Remove silence"), symbol: "scissors") {
                    model.removeSilence(SilenceOptions(thresholdDB: automatic ? nil : threshold, minimumSilence: Double(minimum), padding: Double(min(padding, minimum / 2 - 0.02))))
                }
            }
        }
    }

    private func tool(_ title: String, _ symbol: String, tint: Color = Theme.text, active: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .foregroundColor(active ? .black : tint)
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(active ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(title)
    }
}

struct VolumePanel: View {
    @ObservedObject var model: EditorModel

    private var clip: Clip? { model.targetClips.first }
    private var maxFade: Float { min(10, Float(clip?.length ?? 0) / Float(projectSampleRate)) }

    private func binding(_ get: @escaping (Clip) -> Float, _ set: @escaping (inout Clip, Float) -> Void) -> Binding<Float> {
        Binding(get: { clip.map(get) ?? 0 }, set: { v in model.updateClips { set(&$0, v) } })
    }

    var body: some View {
        VStack(spacing: 18) {
            SliderRow(title: L("Clip volume"), value: binding({ $0.gainDB }, { $0.gainDB = $1 }), range: -40...20, format: ValueText.db, reset: 0, onCommit: model.commitLive)
            if maxFade > 0.05 {
                SliderRow(title: L("Fade in"), value: binding({ Float($0.fadeIn) / Float(projectSampleRate) }, { $0.fadeIn = Int($1 * Float(projectSampleRate)) }),
                          range: 0...maxFade, format: { String(format: "%.2f s", $0) }, reset: 0, onCommit: model.commitLive)
                SliderRow(title: L("Fade out"), value: binding({ Float($0.fadeOut) / Float(projectSampleRate) }, { $0.fadeOut = Int($1 * Float(projectSampleRate)) }),
                          range: 0...maxFade, format: { String(format: "%.2f s", $0) }, reset: 0, onCommit: model.commitLive)
            }
            SliderRow(title: L("Master volume"), value: model.master(\.gainDB), range: -30...12, format: ValueText.db, reset: 0, onCommit: model.commitLive)
        }
    }
}

struct SpeedPanel: View {
    @ObservedObject var model: EditorModel
    private let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private var clip: Clip? { model.targetClips.first }

    private func apply(speed: Double? = nil, pitch: Float? = nil, preserve: Bool? = nil) {
        guard let c = clip else { return }
        model.setSpeed(speed ?? c.speed, pitch: pitch ?? c.pitchSemitones, preservePitch: preserve ?? c.preservePitch)
    }

    var body: some View {
        VStack(spacing: 18) {
            // Logarithmic, so that slowing down and speeding up feel alike.
            SliderRow(title: L("Speed"), value: Binding(get: { Float(log2(clip?.speed ?? 1)) }, set: { v in
                var s = pow(2, Double(v))
                if abs(s - 1) < 0.03 { s = 1 }
                apply(speed: min(max((s * 100).rounded() / 100, 0.25), 3))
            }), range: -2...Float(log2(3.0)), format: { String(format: "%.2fx", pow(2, Double($0))) }, reset: 0, onCommit: model.commitLive)
            HStack(spacing: 6) {
                ForEach(speeds, id: \.self) { s in
                    Chip(title: String(format: "%gx", s), selected: clip?.speed == s) { apply(speed: s); model.commitLive(); Haptics.tick() }
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            Toggle(L("Keep the pitch when changing speed"), isOn: Binding(get: { clip?.preservePitch ?? true }, set: { apply(preserve: $0); model.commitLive() }))
            SliderRow(title: L("Clip pitch"), value: Binding(get: { clip?.pitchSemitones ?? 0 }, set: { apply(pitch: ($0 * 10).rounded() / 10) }),
                      range: -12...12, format: ValueText.semitones, reset: 0, onCommit: model.commitLive)
        }
    }
}

struct TrackPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                Chip(title: L("Mute"), selected: model.track.isMuted) { model.trackValue(\.isMuted).wrappedValue.toggle(); model.commitLive(); Haptics.tick() }
                Chip(title: L("Solo"), selected: model.track.isSolo) { model.trackValue(\.isSolo).wrappedValue.toggle(); model.commitLive(); Haptics.tick() }
            }
            SliderRow(title: L("Track volume"), value: model.trackValue(\.gainDB), range: -40...12, format: ValueText.db, reset: 0, onCommit: model.commitLive)
            SliderRow(title: L("Balance"), value: model.trackValue(\.pan), range: -1...1,
                      format: { abs($0) < 0.01 ? "C" : ($0 < 0 ? "L \(Int(-$0 * 100))" : "R \(Int($0 * 100))") }, reset: 0, onCommit: model.commitLive)
                .environment(\.layoutDirection, .leftToRight)
            Button(role: .destructive) { model.removeTrack(); model.panel = nil } label: {
                Label(L("Delete track"), systemImage: "trash").frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).foregroundColor(Theme.record)
            }
            .buttonStyle(PressStyle())
        }
    }
}
