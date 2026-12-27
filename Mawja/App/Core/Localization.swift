import MawjaCore
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, ar, en
    var id: String { rawValue }

    /// The language actually shown.
    var code: String {
        if self != .system { return rawValue }
        let preferred = Bundle.main.preferredLocalizations.first ?? "en"
        return preferred.hasPrefix("ar") ? "ar" : "en"
    }
}

/// In-app language switch. English source strings double as keys.
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()
    private static let key = "appLanguage"

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.key)
            bundle = Self.bundle(for: language)
        }
    }
    private(set) var bundle: Bundle

    private init() {
        let saved = AppLanguage(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .system
        language = saved
        bundle = Self.bundle(for: saved)
    }

    private static func bundle(for language: AppLanguage) -> Bundle {
        Bundle.main.path(forResource: language.code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }

    var isRTL: Bool { language.code == "ar" }
    var layoutDirection: LayoutDirection { isRTL ? .rightToLeft : .leftToRight }
    var locale: Locale { Locale(identifier: language.code) }
}

func L(_ key: String) -> String {
    LanguageManager.shared.bundle.localizedString(forKey: key, value: key, table: nil)
}

func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale(identifier: "en_US_POSIX"), arguments: args)
}

func userMessage(for error: Error) -> String {
    guard let e = error as? MawjaError else { return error.localizedDescription }
    switch e {
    case .cannotOpen(let n): return L("Could not open %@.", n)
    case .cannotWrite: return L("Could not write the file. Check the free storage on your iPhone.")
    case .unsupportedFormat: return L("This file format is not supported.")
    case .noAudioTrack: return L("This file contains no audio.")
    case .cancelled: return L("Cancelled")
    case .emptyProject: return L("The project is empty. Import or record audio first.")
    case .diskFull: return L("There is not enough free storage on your iPhone.")
    case .encoder(let m): return L("Encoding failed: %@", m)
    case .microphoneDenied: return L("Mawja has no access to the microphone. Allow it in Settings to record.")
    case .corruptProject: return L("This project file is damaged and could not be opened.")
    }
}

enum TimeText {
    /// 1:02.3 or 1:00:02.3 with western digits, matching the ruler.
    static func precise(_ frames: Int) -> String {
        let tenths = max(0, frames) / (projectSampleRate / 10)
        let s = tenths / 10
        let base = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
        return base + ".\(tenths % 10)"
    }

    static func short(_ frames: Int) -> String {
        let s = Int((Double(max(0, frames)) / Double(projectSampleRate)).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
