import MawjaCore
import SwiftUI

struct EnhancePanel: View {
    @ObservedObject var model: EditorModel
    @State private var target: Float = -16

    private var applied: Bool { model.track.effects.presetID == EditorModel.enhancePresetID }

    var body: some View {
        VStack(spacing: 16) {
            Text(L("Analyzes your recording and sets noise reduction, EQ, de-esser, compression and loudness for it."))
                .font(.subheadline).foregroundColor(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Chip(title: L("Podcast"), selected: target == -16) { target = -16; Haptics.tick() }
                Chip(title: L("Reels / Shorts"), selected: target == -14) { target = -14; Haptics.tick() }
            }
            PrimaryButton(title: applied ? L("Analyze again") : L("Studio Enhance"), symbol: "wand.and.stars") { model.studioEnhance(target: target) }
                .accessibilityIdentifier("studioEnhance")
            if applied {
                SliderRow(title: L("Intensity"), value: model.effect(\.intensity), range: 0...1, format: ValueText.percent, reset: 1, onCommit: model.commitLive)
                if let r = model.enhancementReport { report(r) }
            }
        }
    }

    private func report(_ r: VoiceReport) -> some View {
        Card(title: L("Analysis"), symbol: "chart.bar.fill") {
            line(L("Signal to noise"), ValueText.dbPlain(r.snr))
            if let l = r.lufs { line(L("Loudness before"), String(format: "%.1f LUFS", l)) }
            line(L("Electrical hum"), r.humHz > 0 ? ValueText.hz(r.humHz) : L("None"))
            line(L("Clipping"), r.clippedSamples > 0 ? L("Detected") : L("None"))
        }
    }

    private func line(_ a: String, _ b: String) -> some View {
        HStack {
            Text(a).foregroundColor(Theme.secondaryText)
            Spacer()
            Text(b).font(.subheadline.monospacedDigit().weight(.semibold))
        }
        .font(.subheadline)
    }
}

struct NoisePanel: View {
    @ObservedObject var model: EditorModel

    private var strength: Float { model.track.effects.settings.noise.strength }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                Chip(title: L("Off"), selected: strength == 0) { model.setNoise(0) }
                Chip(title: L("Light"), selected: strength == NoisePreset.light.strength) { model.setNoise(NoisePreset.light.strength) }
                Chip(title: L("Balanced"), selected: strength == NoisePreset.balanced.strength) { model.setNoise(NoisePreset.balanced.strength) }
                Chip(title: L("Strong"), selected: strength == NoisePreset.strong.strength) { model.setNoise(NoisePreset.strong.strength) }
            }
            SliderRow(title: L("Strength"), value: model.setting(\.noise.strength), range: 0...1, format: ValueText.percent, reset: 0, onCommit: commit)
            SliderRow(title: L("Voice isolation"), value: model.setting(\.noise.isolation), range: 0...1, format: ValueText.percent, reset: 0, onCommit: commit)
                .disabled(strength == 0)
                .opacity(strength == 0 ? 0.4 : 1)
            Text(L("Isolation also mutes keyboard clicks and other sounds between words."))
                .font(.caption).foregroundColor(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Electrical hum")).font(.subheadline).foregroundColor(Theme.secondaryText)
                Picker(L("Electrical hum"), selection: model.committed(model.setting(\.noise.humHz))) {
                    Text(L("Off")).tag(Float(0))
                    Text("50 Hz").tag(Float(50))
                    Text("60 Hz").tag(Float(60))
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private func commit() {
        model.effect(\.noiseIsFromPreset).wrappedValue = false
        model.commitLive()
    }
}

struct FiltersPanel: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject private var library: LibraryModel
    @State private var naming = false
    @State private var name = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
    private var fx: TrackEffects { model.track.effects }

    var body: some View {
        VStack(spacing: 18) {
            if fx.presetID != VoicePreset.original.id {
                SliderRow(title: fx.presetID == VoicePreset.deepVoice.id ? L("Deep Voice intensity") : L("Intensity"),
                          value: model.effect(\.intensity), range: 0...1, format: ValueText.percent, reset: 1, onCommit: model.commitLive)
            }
            if fx.presetID == VoicePreset.deepVoice.id {
                SliderRow(title: L("Extra depth"), value: model.setting(\.pitch.semitones), range: -2...0, format: ValueText.semitones, reset: 0, onCommit: model.commitLive)
                Text(L("Lowers the pitch slightly while keeping your natural vocal character."))
                    .font(.caption).foregroundColor(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            }
            grid(VoicePreset.builtIn)
            HStack {
                Text(L("My presets")).font(.headline)
                Spacer()
                Button { name = ""; naming = true } label: { Label(L("Save current"), systemImage: "plus") }.font(.subheadline.weight(.semibold))
            }
            if library.userPresets.isEmpty {
                Text(L("Adjust any filter with the equalizer and effects, then save it here."))
                    .font(.caption).foregroundColor(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                grid(library.userPresets)
            }
        }
        .alert(L("Save preset"), isPresented: $naming) {
            TextField(L("Name"), text: $name)
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Save")) {
                let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                model.apply(library.savePreset(name: n.isEmpty ? L("My preset") : n, settings: fx.effective))
            }
        }
    }

    private func grid(_ presets: [VoicePreset]) -> some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(presets) { p in
                let selected = fx.presetID == p.id
                Button { model.apply(p) } label: {
                    VStack(spacing: 7) {
                        Image(systemName: p.symbol).font(.system(size: 20, weight: .medium)).frame(height: 26)
                        Text(p.isBuiltIn ? L(p.name) : p.name)
                            .font(.system(size: 11, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                    }
                    .foregroundColor(selected ? .black : Theme.text)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 78)
                    .background(selected ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("preset.\(p.id)")
                .contextMenu {
                    if !p.isBuiltIn {
                        Button(role: .destructive) { library.deletePreset(p.id) } label: { Label(L("Delete"), systemImage: "trash") }
                    }
                }
            }
        }
    }
}

struct EqualizerPanel: View {
    @ObservedObject var model: EditorModel
    @State private var parametric = false
    @State private var selectedBand: UUID?

    private var eq: EQSettings { model.track.effects.settings.eq }

    var body: some View {
        VStack(spacing: 16) {
            Picker(L("Mode"), selection: $parametric) {
                Text(L("10 bands")).tag(false)
                Text(L("Parametric")).tag(true)
            }
            .pickerStyle(.segmented)
            EQGraph(model: model, selectedBand: $selectedBand, editable: parametric).frame(height: 130)
            if parametric { parametricControls } else { graphic }
            SliderRow(title: L("Bass"), value: model.setting(\.eq.bassDB), range: -12...12, format: ValueText.db, reset: 0, onCommit: model.commitLive)
            SliderRow(title: L("Treble"), value: model.setting(\.eq.trebleDB), range: -12...12, format: ValueText.db, reset: 0, onCommit: model.commitLive)
            Card(title: L("Low cut"), isOn: model.committed(cut(\.eq.highPassHz, on: 80))) {
                SliderRow(title: L("Frequency"), value: model.setting(\.eq.highPassHz), range: 20...400, format: ValueText.hz, reset: 80, onCommit: model.commitLive)
            }
            Card(title: L("High cut"), isOn: model.committed(cut(\.eq.lowPassHz, on: 12_000))) {
                SliderRow(title: L("Frequency"), value: model.setting(\.eq.lowPassHz), range: 2000...20_000, format: ValueText.hz, reset: 12_000, onCommit: model.commitLive)
            }
            Button(L("Reset equalizer")) { model.setting(\.eq).wrappedValue = EQSettings(); model.commitLive(); Haptics.tap() }
                .foregroundColor(Theme.record)
        }
    }

    private func cut(_ path: WritableKeyPath<VoiceSettings, Float>, on value: Float) -> Binding<Bool> {
        let b = model.setting(path)
        return Binding(get: { b.wrappedValue > 0 }, set: { b.wrappedValue = $0 ? value : 0 })
    }

    private var graphic: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<EQSettings.graphicFrequencies.count, id: \.self) { i in
                let f = EQSettings.graphicFrequencies[i]
                VerticalFader(value: Binding(
                    get: { i < eq.graphic.count ? eq.graphic[i] : 0 },
                    set: { v in
                        var g = eq.graphic
                        g[i] = v
                        model.setting(\.eq.graphic).wrappedValue = g
                    }), range: -12...12, label: f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))", onCommit: model.commitLive)
            }
        }
        .frame(height: 170)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func band(_ id: UUID) -> Binding<EQBand> {
        Binding(
            get: { eq.bands.first { $0.id == id } ?? EQBand(.peak, 1000) },
            set: { v in
                var b = eq.bands
                guard let i = b.firstIndex(where: { $0.id == id }) else { return }
                b[i] = v
                model.setting(\.eq.bands).wrappedValue = b
            }
        )
    }

    private var parametricControls: some View {
        VStack(spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(eq.bands.enumerated()), id: \.element.id) { i, b in
                        Chip(title: "\(i + 1)", selected: selectedBand == b.id) { selectedBand = b.id; Haptics.tick() }.frame(width: 46)
                    }
                    if eq.bands.count < EQSettings.maxBands {
                        Button {
                            let b = EQBand(.peak, 1000, 0, q: 1)
                            model.setting(\.eq.bands).wrappedValue = eq.bands + [b]
                            model.commitLive()
                            selectedBand = b.id
                            Haptics.tap()
                        } label: { Label(L("Add band"), systemImage: "plus").font(.subheadline.weight(.semibold)).padding(10) }
                    }
                }
            }
            if let id = selectedBand, eq.bands.contains(where: { $0.id == id }) {
                let b = band(id)
                Picker(L("Type"), selection: model.committed(b.type)) {
                    Text(L("Bell")).tag(BandType.peak)
                    Text(L("Low shelf")).tag(BandType.lowShelf)
                    Text(L("High shelf")).tag(BandType.highShelf)
                    Text(L("Notch")).tag(BandType.notch)
                }
                .pickerStyle(.segmented)
                SliderRow(title: L("Frequency"), value: Binding(get: { log10f(b.wrappedValue.frequency) }, set: { b.wrappedValue.frequency = powf(10, $0) }),
                          range: log10f(20)...log10f(20_000), format: { ValueText.hz(powf(10, $0)) }, reset: 3, onCommit: model.commitLive)
                if b.wrappedValue.type != .notch {
                    SliderRow(title: L("Gain"), value: b.gainDB, range: -15...15, format: ValueText.db, reset: 0, onCommit: model.commitLive)
                }
                SliderRow(title: L("Width (Q)"), value: b.q, range: 0.3...10, format: { String(format: "%.1f", $0) }, reset: 1, onCommit: model.commitLive)
                Button(L("Remove band"), role: .destructive) {
                    model.setting(\.eq.bands).wrappedValue = eq.bands.filter { $0.id != id }
                    model.commitLive()
                    selectedBand = nil
                }
                .foregroundColor(Theme.record)
            } else {
                Text(L("Add a band or drag a point on the curve.")).font(.caption).foregroundColor(Theme.secondaryText)
            }
        }
    }
}

/// Real frequency response of the current settings; parametric bands can be dragged.
struct EQGraph: View {
    @ObservedObject var model: EditorModel
    @Binding var selectedBand: UUID?
    let editable: Bool
    private let limit = 18.0

    private func x(_ f: Double, _ w: CGFloat) -> CGFloat { CGFloat(log10(f / 20) / 3) * w }
    private func frequency(_ x: CGFloat, _ w: CGFloat) -> Float { Float(20 * pow(10, Double(min(max(x / w, 0), 1)) * 3)) }
    private func y(_ db: Double, _ h: CGFloat) -> CGFloat { h / 2 - CGFloat(min(max(db, -limit), limit) / limit) * h / 2 }

    var body: some View {
        let eq = model.track.effects.settings.eq
        GeometryReader { g in
            ZStack {
                Canvas { ctx, size in
                    for f in [50.0, 100, 200, 500, 1000, 2000, 5000, 10_000] {
                        ctx.fill(Path(CGRect(x: x(f, size.width), y: 0, width: 0.5, height: size.height)), with: .color(.white.opacity(0.1)))
                    }
                    for db in [-12.0, 0, 12] {
                        ctx.fill(Path(CGRect(x: 0, y: y(db, size.height), width: size.width, height: 0.5)), with: .color(.white.opacity(db == 0 ? 0.3 : 0.1)))
                    }
                    var line = Path()
                    for i in 0...120 {
                        let px = size.width * CGFloat(i) / 120
                        let p = CGPoint(x: px, y: y(eq.responseDB(at: Double(frequency(px, size.width))), size.height))
                        if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                    }
                    var fill = line
                    fill.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    fill.addLine(to: CGPoint(x: 0, y: size.height / 2))
                    fill.closeSubpath()
                    ctx.fill(fill, with: .color(Theme.accent.opacity(0.18)))
                    ctx.stroke(line, with: .color(Theme.accent), lineWidth: 2)
                }
                if editable {
                    ForEach(eq.bands) { b in
                        Circle()
                            .fill(selectedBand == b.id ? Theme.accent : Theme.text)
                            .frame(width: 18, height: 18)
                            .padding(10)
                            .contentShape(Circle())
                            .position(x: x(Double(b.frequency), g.size.width), y: y(Double(b.gainDB), g.size.height))
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("eq"))
                                .onChanged { v in
                                    selectedBand = b.id
                                    var bands = model.track.effects.settings.eq.bands
                                    guard let i = bands.firstIndex(where: { $0.id == b.id }) else { return }
                                    bands[i].frequency = frequency(v.location.x, g.size.width)
                                    if bands[i].type != .notch {
                                        let db = Double((g.size.height / 2 - v.location.y) / (g.size.height / 2)) * limit
                                        bands[i].gainDB = Float(min(max(db, -15), 15))
                                    }
                                    model.setting(\.eq.bands).wrappedValue = bands
                                }
                                .onEnded { _ in model.commitLive() })
                    }
                }
            }
            .coordinateSpace(name: "eq")
        }
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityLabel(L("Frequency response"))
    }
}

struct VerticalFader: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let label: String
    let onCommit: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Text(String(format: "%+.0f", value)).font(.system(size: 9).monospacedDigit()).foregroundColor(Theme.secondaryText)
            GeometryReader { g in
                let t = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
                ZStack {
                    Capsule().fill(Theme.raised).frame(width: 5)
                    Capsule().fill(Theme.accent)
                        .frame(width: 5, height: abs(t - 0.5) * g.size.height)
                        .position(x: g.size.width / 2, y: g.size.height * (1 - (t + 0.5) / 2))
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.text).frame(width: 22, height: 12)
                        .position(x: g.size.width / 2, y: g.size.height * (1 - t))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        let p = Float(min(max(1 - v.location.y / g.size.height, 0), 1))
                        var n = range.lowerBound + p * (range.upperBound - range.lowerBound)
                        if abs(n) < 0.6 { n = 0 }
                        value = (n * 2).rounded() / 2
                    }
                    .onEnded { _ in onCommit() })
                .onTapGesture(count: 2) { value = 0; onCommit(); Haptics.tick() }
            }
            Text(label).font(.system(size: 9, weight: .medium)).foregroundColor(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(ValueText.db(value))
        .accessibilityAdjustableAction { d in
            value = min(max(value + (d == .increment ? 1 : -1), range.lowerBound), range.upperBound)
            onCommit()
        }
    }
}

struct EffectsPanel: View {
    @ObservedObject var model: EditorModel

    private func row(_ title: String, _ path: WritableKeyPath<VoiceSettings, Float>, _ range: ClosedRange<Float>, _ format: @escaping (Float) -> String, reset: Float) -> some View {
        SliderRow(title: L(title), value: model.setting(path), range: range, format: format, reset: reset, onCommit: model.commitLive)
    }

    private func toggle(_ path: WritableKeyPath<VoiceSettings, Bool>) -> Binding<Bool> { model.committed(model.setting(path)) }

    var body: some View {
        VStack(spacing: 12) { dynamics; tone; space; output }
    }

    @ViewBuilder private var dynamics: some View {
        Card(title: L("Compressor"), symbol: "arrow.down.right.and.arrow.up.left", isOn: toggle(\.compressor.enabled)) {
            row("Threshold", \.compressor.thresholdDB, -50...0, ValueText.dbPlain, reset: -20)
            row("Ratio", \.compressor.ratio, 1...12, ValueText.ratio, reset: 3)
            row("Attack", \.compressor.attackMS, 0.5...100, ValueText.ms, reset: 10)
            row("Release", \.compressor.releaseMS, 20...800, ValueText.ms, reset: 100)
            row("Soft knee", \.compressor.kneeDB, 0...20, ValueText.dbPlain, reset: 8)
            row("Makeup gain", \.compressor.makeupDB, -12...18, ValueText.db, reset: 0)
            Toggle(L("Automatic makeup gain"), isOn: toggle(\.compressor.autoMakeup)).font(.subheadline)
            Toggle(L("Adapt to the voice level"), isOn: toggle(\.compressor.adaptive)).font(.subheadline)
        }
        Card(title: L("Noise gate"), symbol: "door.left.hand.closed", isOn: toggle(\.gate.enabled)) {
            row("Threshold", \.gate.thresholdDB, -80 ... -15, ValueText.dbPlain, reset: -48)
            row("Reduction", \.gate.rangeDB, 0...60, ValueText.dbPlain, reset: 18)
            row("Hold", \.gate.holdMS, 0...600, ValueText.ms, reset: 120)
            row("Release", \.gate.releaseMS, 20...800, ValueText.ms, reset: 160)
        }
        Card(title: L("De-esser"), symbol: "s.circle", isOn: toggle(\.deEsser.enabled)) {
            row("Threshold", \.deEsser.thresholdDB, -60...0, ValueText.dbPlain, reset: -32)
            row("Reduction", \.deEsser.rangeDB, 0...20, ValueText.dbPlain, reset: 8)
            row("From", \.deEsser.lowHz, 3000...7000, ValueText.hz, reset: 5000)
            row("To", \.deEsser.highHz, 7000...12_000, ValueText.hz, reset: 8000)
        }
        Card(title: L("Automatic volume leveling"), symbol: "chart.line.flattrend.xyaxis", isOn: toggle(\.leveler.enabled)) {
            row("Target level", \.leveler.targetDB, -35 ... -12, ValueText.dbPlain, reset: -22)
            row("Largest correction", \.leveler.maxGainDB, 0...20, ValueText.dbPlain, reset: 10)
        }
    }

    @ViewBuilder private var tone: some View {
        Card(title: L("Pitch & formant"), symbol: "tuningfork") {
            row("Pitch", \.pitch.semitones, -12...12, ValueText.semitones, reset: 0)
            row("Formant", \.pitch.formantSemitones, -8...8, ValueText.semitones, reset: 0)
            Toggle(L("Preserve the natural voice character"), isOn: toggle(\.pitch.preserveFormants)).font(.subheadline)
        }
        Card(title: L("Character"), symbol: "flame.fill") {
            row("Saturation", \.character.saturation, 0...1, ValueText.percent, reset: 0)
            row("Robot", \.character.robot, 0...1, ValueText.percent, reset: 0)
            row("Robot pitch", \.character.robotHz, 60...300, ValueText.hz, reset: 110)
            row("Telephone line", \.character.lofi, 0...1, ValueText.percent, reset: 0)
        }
    }

    @ViewBuilder private var space: some View {
        Card(title: L("Reverb"), symbol: "building.columns.fill") {
            row("Amount", \.space.reverbMix, 0...1, ValueText.percent, reset: 0)
            row("Room size", \.space.reverbSize, 0...1, ValueText.percent, reset: 0.5)
            row("Damping", \.space.reverbDamping, 0...1, ValueText.percent, reset: 0.5)
        }
        Card(title: L("Echo"), symbol: "dot.radiowaves.right") {
            row("Amount", \.space.echoMix, 0...1, ValueText.percent, reset: 0)
            row("Delay", \.space.echoMS, 40...1500, ValueText.ms, reset: 320)
            row("Repeats", \.space.echoFeedback, 0...0.85, ValueText.percent, reset: 0.35)
        }
    }

    @ViewBuilder private var output: some View {
        Card(title: L("Stereo & mono"), symbol: "circle.lefthalf.filled") {
            HStack(spacing: 8) {
                Chip(title: L("Stereo"), selected: model.track.effects.settings.output.channelMode == .stereo) { model.committed(model.setting(\.output.channelMode)).wrappedValue = .stereo }
                Chip(title: L("Mono"), selected: model.track.effects.settings.output.channelMode == .mono) { model.committed(model.setting(\.output.channelMode)).wrappedValue = .mono }
            }
            row("Stereo width", \.output.widen, 0...1, ValueText.percent, reset: 0)
        }
        Card(title: L("Limiter"), symbol: "gauge.high", isOn: toggle(\.output.limiter.enabled)) {
            row("Ceiling", \.output.limiter.ceilingDB, -12 ... -0.1, ValueText.db, reset: -1)
            row("Release", \.output.limiter.releaseMS, 10...500, ValueText.ms, reset: 80)
        }
        Card(title: L("Output"), symbol: "speaker.wave.3.fill") {
            row("Output gain", \.output.gainDB, -24...30, ValueText.db, reset: 0)
        }
        LoudnessCard(model: model)
    }
}
