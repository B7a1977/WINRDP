import Foundation

public struct GateSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var thresholdDB: Float = -48
    public var rangeDB: Float = 18
    public var attackMS: Float = 2
    public var holdMS: Float = 120
    public var releaseMS: Float = 160
    public init(enabled: Bool = false, thresholdDB: Float = -48, rangeDB: Float = 18) {
        self.enabled = enabled; self.thresholdDB = thresholdDB; self.rangeDB = rangeDB
    }
}

public struct CompressorSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var thresholdDB: Float = -20
    public var ratio: Float = 3
    public var attackMS: Float = 10
    public var releaseMS: Float = 100
    public var kneeDB: Float = 8
    public var autoMakeup = true
    public var makeupDB: Float = 0
    public var adaptive = true
    public init(enabled: Bool = false, thresholdDB: Float = -20, ratio: Float = 3, attackMS: Float = 10,
                releaseMS: Float = 100, kneeDB: Float = 8, makeupDB: Float = 0) {
        self.enabled = enabled; self.thresholdDB = thresholdDB; self.ratio = ratio
        self.attackMS = attackMS; self.releaseMS = releaseMS; self.kneeDB = kneeDB; self.makeupDB = makeupDB
    }
}

public struct DeEsserSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var lowHz: Float = 5000
    public var highHz: Float = 8000
    public var thresholdDB: Float = -32
    public var rangeDB: Float = 8
    public init(enabled: Bool = false, thresholdDB: Float = -32, rangeDB: Float = 8) {
        self.enabled = enabled; self.thresholdDB = thresholdDB; self.rangeDB = rangeDB
    }
}

public struct LevelerSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var targetDB: Float = -22
    public var maxGainDB: Float = 10
    public var gateDB: Float = -45
    public init() {}
}

public struct LimiterSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var ceilingDB: Float = -1
    public var releaseMS: Float = 80
    public init(enabled: Bool = false, ceilingDB: Float = -1) { self.enabled = enabled; self.ceilingDB = ceilingDB }
}

public struct NoiseReductionSettings: Codable, Equatable, Sendable {
    /// 0...1
    public var strength: Float = 0
    /// Extra attenuation of everything the network does not classify as speech, 0...1.
    public var isolation: Float = 0
    /// 0 = off, otherwise the mains frequency (50 or 60 Hz) whose harmonics are notched.
    public var humHz: Float = 0
    public init(strength: Float = 0, isolation: Float = 0, humHz: Float = 0) {
        self.strength = strength; self.isolation = isolation; self.humHz = humHz
    }
}

public enum NoisePreset: String, CaseIterable, Codable, Sendable {
    case light, balanced, strong
    public var strength: Float {
        switch self {
        case .light: return 0.35
        case .balanced: return 0.65
        case .strong: return 1
        }
    }
}

public struct EQBand: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var type: BandType
    public var frequency: Float
    public var gainDB: Float
    public var q: Float
    public init(_ type: BandType, _ frequency: Float, _ gainDB: Float = 0, q: Float = 1) {
        self.type = type; self.frequency = frequency; self.gainDB = gainDB; self.q = q
    }
}

public struct EQSettings: Codable, Equatable, Sendable {
    public static let graphicFrequencies: [Float] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let maxBands = 8
    /// 0 disables the filter.
    public var highPassHz: Float = 0
    public var lowPassHz: Float = 0
    public var bands: [EQBand] = []
    public var graphic: [Float] = Array(repeating: 0, count: 10)
    public var bassDB: Float = 0
    public var trebleDB: Float = 0
    public init(highPassHz: Float = 0, lowPassHz: Float = 0, bands: [EQBand] = []) {
        self.highPassHz = highPassHz; self.lowPassHz = lowPassHz; self.bands = bands
    }

    /// Combined magnitude response, used by the EQ graph and by the tests.
    public func responseDB(at f: Double) -> Double {
        let sr = AudioConstants.sampleRate
        func m(_ t: BandType, _ freq: Float, _ g: Float, _ q: Double) -> Double {
            BiquadCoefficients(t, frequency: Double(freq), gainDB: Double(g), q: q, sampleRate: sr).magnitudeDB(at: f, sampleRate: sr)
        }
        var sum = 0.0
        if highPassHz > 0 { sum += m(.highPass, highPassHz, 0, 0.7071) }
        if lowPassHz > 0 { sum += m(.lowPass, lowPassHz, 0, 0.5412) + m(.lowPass, lowPassHz, 0, 1.3066) }
        for b in bands { sum += m(b.type, b.frequency, b.gainDB, Double(b.q)) }
        for (i, g) in graphic.enumerated() where g != 0 { sum += m(.peak, Self.graphicFrequencies[i], g, 1.41) }
        if bassDB != 0 { sum += m(.lowShelf, 120, bassDB, 0.7071) }
        if trebleDB != 0 { sum += m(.highShelf, 6000, trebleDB, 0.7071) }
        return sum
    }
}

public struct PitchSettings: Codable, Equatable, Sendable {
    public var semitones: Float = 0
    public var formantSemitones: Float = 0
    public var preserveFormants = true
    public init(semitones: Float = 0, formantSemitones: Float = 0, preserveFormants: Bool = true) {
        self.semitones = semitones; self.formantSemitones = formantSemitones; self.preserveFormants = preserveFormants
    }
}

public struct CharacterSettings: Codable, Equatable, Sendable {
    /// Soft saturation drive, 0...1.
    public var saturation: Float = 0
    public var robot: Float = 0
    public var robotHz: Float = 110
    /// Companded, band-limited "old hardware" sound, 0...1.
    public var lofi: Float = 0
    public init(saturation: Float = 0, robot: Float = 0, lofi: Float = 0) {
        self.saturation = saturation; self.robot = robot; self.lofi = lofi
    }
}

public struct SpaceSettings: Codable, Equatable, Sendable {
    public var echoMix: Float = 0
    public var echoMS: Float = 320
    public var echoFeedback: Float = 0.35
    public var reverbMix: Float = 0
    public var reverbSize: Float = 0.5
    public var reverbDamping: Float = 0.5
    public init(echoMix: Float = 0, echoMS: Float = 320, echoFeedback: Float = 0.35,
                reverbMix: Float = 0, reverbSize: Float = 0.5, reverbDamping: Float = 0.5) {
        self.echoMix = echoMix; self.echoMS = echoMS; self.echoFeedback = echoFeedback
        self.reverbMix = reverbMix; self.reverbSize = reverbSize; self.reverbDamping = reverbDamping
    }
}

public enum ChannelMode: String, Codable, CaseIterable, Sendable { case stereo, mono }

public struct OutputSettings: Codable, Equatable, Sendable {
    public var gainDB: Float = 0
    public var channelMode: ChannelMode = .stereo
    /// Mono-compatible pseudo stereo width, 0...1.
    public var widen: Float = 0
    public var limiter = LimiterSettings()
    public init() {}
}

/// Every parameter of a track's voice chain.
public struct VoiceSettings: Codable, Equatable, Sendable {
    public var noise = NoiseReductionSettings()
    public var pitch = PitchSettings()
    public var gate = GateSettings()
    public var leveler = LevelerSettings()
    public var eq = EQSettings()
    public var deEsser = DeEsserSettings()
    public var compressor = CompressorSettings()
    public var character = CharacterSettings()
    public var space = SpaceSettings()
    public var output = OutputSettings()

    public init() {}

    /// Scales the tonal part of the chain towards neutral. Noise reduction keeps its own
    /// strength slider, and the limiter stays a safety net at every intensity.
    public func scaled(by intensity: Float) -> VoiceSettings {
        let t = clampf(intensity, 0, 1)
        guard t < 0.9995 else { return self }
        var s = self
        func mix(_ v: Float) -> Float { v * t }
        func geo(_ from: Float, _ to: Float) -> Float { from * powf(to / from, t) }
        s.pitch.semitones = mix(pitch.semitones)
        s.pitch.formantSemitones = mix(pitch.formantSemitones)
        s.gate.rangeDB = mix(gate.rangeDB)
        s.leveler.maxGainDB = mix(leveler.maxGainDB)
        if eq.highPassHz > 0 { s.eq.highPassHz = geo(10, eq.highPassHz) }
        if eq.lowPassHz > 0 { s.eq.lowPassHz = geo(22_000, eq.lowPassHz) }
        for i in eq.bands.indices { s.eq.bands[i].gainDB = mix(eq.bands[i].gainDB) }
        s.eq.graphic = eq.graphic.map(mix)
        s.eq.bassDB = mix(eq.bassDB)
        s.eq.trebleDB = mix(eq.trebleDB)
        s.deEsser.rangeDB = mix(deEsser.rangeDB)
        s.compressor.ratio = 1 + mix(compressor.ratio - 1)
        s.compressor.makeupDB = mix(compressor.makeupDB)
        s.character.saturation = mix(character.saturation)
        s.character.robot = mix(character.robot)
        s.character.lofi = mix(character.lofi)
        s.space.echoMix = mix(space.echoMix)
        s.space.reverbMix = mix(space.reverbMix)
        s.output.gainDB = mix(output.gainDB)
        s.output.widen = mix(output.widen)
        return s
    }

    /// How long the chain keeps sounding after its input stops.
    public var tailSeconds: Double {
        var t = 0.0
        if space.reverbMix > 0.001 { t = max(t, 0.6 + Double(space.reverbSize) * 3) }
        if space.echoMix > 0.001 {
            // Time until the repeats fall 50 dB.
            let fb = Double(min(max(space.echoFeedback, 0.01), 0.9))
            t = max(t, Double(space.echoMS) / 1000 * (1 + 2.5 / -log10(fb)))
        }
        return min(t, 12)
    }
}

/// What a track stores: which filter was picked, how strongly, and the resulting parameters.
public struct TrackEffects: Codable, Equatable, Sendable {
    public var presetID = VoicePreset.original.id
    public var intensity: Float = 1
    public var settings = VoiceSettings()
    public var bypassed = false

    public init() {}

    public var effective: VoiceSettings { settings.scaled(by: intensity) }

    /// Whether the current noise settings came with the preset rather than from the user.
    public var noiseIsFromPreset = false

    /// Applies a preset but keeps the user's own noise reduction unless the preset brings its own.
    public mutating func apply(_ preset: VoicePreset) {
        let userNoise = noiseIsFromPreset ? NoiseReductionSettings() : settings.noise
        settings = preset.settings
        noiseIsFromPreset = preset.settings.noise != NoiseReductionSettings()
        if !noiseIsFromPreset { settings.noise = userNoise }
        presetID = preset.id
        intensity = 1
        bypassed = false
    }
}
