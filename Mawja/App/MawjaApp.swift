import MawjaCore
import SwiftUI

@main
struct MawjaApp: App {
    @StateObject private var library = LibraryModel()
    @ObservedObject private var language = LanguageManager.shared

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(library)
                .environmentObject(language)
                .environment(\.layoutDirection, language.layoutDirection)
                .environment(\.locale, language.locale)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
