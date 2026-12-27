import Foundation

public struct VoicePreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// Display name for user presets; built-in presets are localized by id.
    public var name: String
    public var symbol: String
    public var settings: VoiceSettings
    public var isBuiltIn: Bool

    public init(id: String = UUID().uuidString, name: String, symbol: String = "person.wave.2", settings: VoiceSettings, isBuiltIn: Bool = false) {
        self.id = id; self.name = name; self.symbol = symbol; self.settings = settings; self.isBuiltIn = isBuiltIn
    }

    private static func make(_ id: String, _ name: String, _ symbol: String, _ build: (inout VoiceSettings) -> Void) -> VoicePreset {
        var s = VoiceSettings()
        build(&s)
        return VoicePreset(id: id, name: name, symbol: symbol, settings: s, isBuiltIn: true)
    }

    public static let original = make("original", "Original", "waveform") { _ in }

    /// The chain requested in the product brief, with its exact starting values.
    public static let deepVoice = make("deepVoice", "Deep Voice", "waveform.path.badge.plus") { s in
        s.eq = EQSettings(highPassHz: 70, bands: [
            EQBand(.lowShelf, 110, 4, q: 0.7071),
            EQBand(.peak, 180, 2, q: 1),
            EQBand(.peak, 350, -3, q: 1.1),
            EQBand(.peak, 3500, 3, q: 0.9),
            EQBand(.highShelf, 10_000, 2, q: 0.7071),
        ])
        s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -32, rangeDB: 9)
        s.gate = GateSettings(enabled: true, thresholdDB: -50, rangeDB: 14)
        s.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 3, attackMS: 10, releaseMS: 100, kneeDB: 8)
        s.character.saturation = 0.28
        s.output.limiter = LimiterSettings(enabled: true, ceilingDB: -1)
    }

    public static let builtIn: [VoicePreset] = [
        original,
        deepVoice,
        make("studio", "Studio Quality", "music.mic") { s in
            s.eq = EQSettings(highPassHz: 75, bands: [
                EQBand(.peak, 220, 1, q: 0.9), EQBand(.peak, 420, -2, q: 1.2),
                EQBand(.peak, 4200, 2, q: 0.8), EQBand(.highShelf, 11_000, 2.5, q: 0.7071),
            ])
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -32, rangeDB: 7)
            s.gate = GateSettings(enabled: true, thresholdDB: -54, rangeDB: 10)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 2.5, attackMS: 12, releaseMS: 120, kneeDB: 10)
            s.character.saturation = 0.1
            s.output.limiter.enabled = true
        },
        make("podcast", "Podcast Pro", "mic.fill") { s in
            s.eq = EQSettings(highPassHz: 80, bands: [
                EQBand(.lowShelf, 130, 2, q: 0.7071), EQBand(.peak, 320, -2.5, q: 1),
                EQBand(.peak, 2800, 2, q: 0.9), EQBand(.highShelf, 9000, 1, q: 0.7071),
            ])
            s.gate = GateSettings(enabled: true, thresholdDB: -48, rangeDB: 16)
            s.leveler.enabled = true
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -32, rangeDB: 7)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -22, ratio: 3.5, attackMS: 8, releaseMS: 140, kneeDB: 8)
            s.character.saturation = 0.12
            s.output.limiter.enabled = true
        },
        make("radioHost", "Radio Host", "antenna.radiowaves.left.and.right") { s in
            s.eq = EQSettings(highPassHz: 65, bands: [
                EQBand(.lowShelf, 120, 4.5, q: 0.7071), EQBand(.peak, 400, -4, q: 1),
                EQBand(.peak, 3200, 4, q: 0.9), EQBand(.highShelf, 9500, 2.5, q: 0.7071),
            ])
            s.gate = GateSettings(enabled: true, thresholdDB: -46, rangeDB: 18)
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -34, rangeDB: 10)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -26, ratio: 5, attackMS: 5, releaseMS: 80, kneeDB: 6)
            s.character.saturation = 0.35
            s.output.limiter.enabled = true
        },
        make("cinematic", "Cinematic Voice", "film") { s in
            s.pitch = PitchSettings(semitones: -1, formantSemitones: -0.7)
            s.eq = EQSettings(highPassHz: 45, bands: [
                EQBand(.lowShelf, 100, 5, q: 0.7071), EQBand(.peak, 300, -2, q: 1),
                EQBand(.peak, 2500, 2, q: 0.8), EQBand(.highShelf, 9000, 1.5, q: 0.7071),
            ])
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -32, rangeDB: 7)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -24, ratio: 4, attackMS: 15, releaseMS: 180, kneeDB: 8)
            s.character.saturation = 0.3
            s.space = SpaceSettings(reverbMix: 0.13, reverbSize: 0.65, reverbDamping: 0.6)
            s.output.limiter.enabled = true
        },
        make("warm", "Warm Voice", "flame") { s in
            s.eq = EQSettings(highPassHz: 60, bands: [
                EQBand(.lowShelf, 160, 2.5, q: 0.7071), EQBand(.peak, 240, 2, q: 0.8),
                EQBand(.peak, 3000, -1, q: 0.8), EQBand(.highShelf, 8000, -2, q: 0.7071),
            ])
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 2, attackMS: 20, releaseMS: 180, kneeDB: 12)
            s.character.saturation = 0.4
            s.output.limiter.enabled = true
        },
        make("crystal", "Crystal Clear", "sparkles") { s in
            s.eq = EQSettings(highPassHz: 95, bands: [
                EQBand(.peak, 300, -3, q: 0.9), EQBand(.peak, 550, -1.5, q: 1.2),
                EQBand(.peak, 3800, 3.5, q: 0.8), EQBand(.highShelf, 9500, 4, q: 0.7071),
            ])
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -35, rangeDB: 10)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -20, ratio: 2.2, attackMS: 8, releaseMS: 90, kneeDB: 10)
            s.output.limiter.enabled = true
        },
        make("bassBoost", "Bass Boost", "speaker.wave.3.fill") { s in
            s.eq = EQSettings(highPassHz: 35, bands: [EQBand(.peak, 80, 4, q: 0.9), EQBand(.peak, 400, -1.5, q: 1)])
            s.eq.bassDB = 6
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -18, ratio: 2.5, attackMS: 20, releaseMS: 150)
            s.character.saturation = 0.2
            s.output.gainDB = -2
            s.output.limiter.enabled = true
        },
        make("isolation", "Voice Isolation", "person.wave.2.fill") { s in
            s.noise = NoiseReductionSettings(strength: 1, isolation: 0.85)
            s.eq = EQSettings(highPassHz: 90, lowPassHz: 15_000, bands: [EQBand(.peak, 3000, 1.5, q: 0.8)])
            s.gate = GateSettings(enabled: true, thresholdDB: -50, rangeDB: 24)
            s.output.limiter.enabled = true
        },
        make("documentary", "Documentary", "globe.europe.africa.fill") { s in
            s.eq = EQSettings(highPassHz: 60, bands: [
                EQBand(.lowShelf, 130, 3, q: 0.7071), EQBand(.peak, 380, -2, q: 1),
                EQBand(.peak, 2200, 1.2, q: 0.9), EQBand(.highShelf, 10_000, 1, q: 0.7071),
            ])
            s.leveler.enabled = true
            s.deEsser = DeEsserSettings(enabled: true, thresholdDB: -32, rangeDB: 6)
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -21, ratio: 2.5, attackMS: 18, releaseMS: 200, kneeDB: 10)
            s.character.saturation = 0.15
            s.space = SpaceSettings(reverbMix: 0.05, reverbSize: 0.3, reverbDamping: 0.7)
            s.output.limiter.enabled = true
        },
        make("sports", "Sports Commentator", "sportscourt.fill") { s in
            s.eq = EQSettings(highPassHz: 130, lowPassHz: 11_000, bands: [
                EQBand(.peak, 250, -2, q: 1), EQBand(.peak, 1800, 3.5, q: 0.8), EQBand(.peak, 3500, 3, q: 1),
            ])
            s.leveler.enabled = true
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -28, ratio: 7, attackMS: 3, releaseMS: 60, kneeDB: 5)
            s.character.saturation = 0.45
            s.space = SpaceSettings(echoMix: 0.08, echoMS: 95, echoFeedback: 0.15)
            s.output.limiter.enabled = true
        },
        make("vintageRadio", "Vintage Radio", "radio.fill") { s in
            s.eq = EQSettings(highPassHz: 280, lowPassHz: 4200, bands: [EQBand(.peak, 1400, 5, q: 0.9), EQBand(.peak, 700, 2, q: 1.5)])
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -28, ratio: 6, attackMS: 5, releaseMS: 120)
            s.character = CharacterSettings(saturation: 0.75, lofi: 0.35)
            s.output.channelMode = .mono
            s.output.limiter.enabled = true
        },
        make("telephone", "Telephone", "phone.fill") { s in
            s.eq = EQSettings(highPassHz: 340, lowPassHz: 3300, bands: [EQBand(.peak, 1700, 4, q: 1)])
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -26, ratio: 6, attackMS: 3, releaseMS: 80)
            s.character = CharacterSettings(saturation: 0.35, lofi: 0.8)
            s.output.channelMode = .mono
            s.output.limiter.enabled = true
        },
        make("robot", "Robot", "cpu") { s in
            s.eq = EQSettings(highPassHz: 120, bands: [EQBand(.peak, 2500, 3, q: 0.8)])
            s.compressor = CompressorSettings(enabled: true, thresholdDB: -24, ratio: 4)
            s.character = CharacterSettings(saturation: 0.2, robot: 1)
            s.output.limiter.enabled = true
        },
        make("echo", "Echo", "dot.radiowaves.right") { s in
            s.space = SpaceSettings(echoMix: 0.4, echoMS: 340, echoFeedback: 0.42)
            s.output.limiter.enabled = true
        },
        make("reverb", "Reverb", "building.columns.fill") { s in
            s.space = SpaceSettings(reverbMix: 0.35, reverbSize: 0.75, reverbDamping: 0.4)
            s.output.limiter.enabled = true
        },
    ]

    public static func builtIn(id: String) -> VoicePreset? { builtIn.first { $0.id == id } }
}
