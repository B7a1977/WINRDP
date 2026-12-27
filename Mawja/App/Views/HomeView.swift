import MawjaCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var language: LanguageManager
    @State private var openProject: Project?
    @State private var renaming: ProjectSummary?
    @State private var deleting: ProjectSummary?
    @State private var newName = ""
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    newProjectButton
                    if library.projects.isEmpty { emptyState } else { list }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 30)
            }
        }
        .foregroundColor(Theme.text)
        .fullScreenCover(item: $openProject, onDismiss: library.reload) { p in
            EditorView(project: p, store: library.store)
                .environmentObject(library)
                .environment(\.layoutDirection, language.layoutDirection)
                .environment(\.locale, language.locale)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environment(\.layoutDirection, language.layoutDirection)
                .presentationDetents([.medium])
        }
        .alert(L("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L("Name"), text: $newName)
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Save")) { if let r = renaming { library.rename(r.id, to: newName) } }
        }
        .confirmationDialog(L("Delete this project and all of its recordings?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(L("Delete"), role: .destructive) { if let d = deleting { withAnimation(Theme.spring) { library.delete(d.id) } } }
            Button(L("Cancel"), role: .cancel) {}
        }
        .alert(L("Something went wrong"), isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button(L("OK")) {}
        } message: { Text(library.errorMessage ?? "") }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mawja – موجة").font(.system(size: 28, weight: .bold, design: .rounded))
                Text(L("Studio sound for your voice")).font(.subheadline).foregroundColor(Theme.secondaryText)
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.title3).frame(width: 44, height: 44).background(Theme.surface, in: Circle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(L("Settings"))
        }
        .padding(.top, 14)
    }

    private var newProjectButton: some View {
        Button {
            Haptics.tap()
            openProject = library.create()
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").font(.system(size: 38))
                Text(L("New project")).font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .foregroundColor(.black)
            .background(
                LinearGradient(colors: [Theme.accent, Color(hex: 0x3AA8FF)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("newProject")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 44)).foregroundColor(Theme.accent.opacity(0.6))
            Text(L("Your projects will appear here")).foregroundColor(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Recent projects")).font(.headline)
            ForEach(library.projects) { p in
                HStack(spacing: 4) {
                    Button { openProject = library.open(p.id) } label: { row(p) }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("project")
                    Menu { actions(p) } label: {
                        Image(systemName: "ellipsis").frame(width: 40, height: 54).contentShape(Rectangle())
                    }
                    .accessibilityLabel(L("More"))
                }
                .padding(.leading, 12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contextMenu { actions(p) }
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
    }

    private func row(_ p: ProjectSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.title3)
                .foregroundColor(Theme.accent)
                .frame(width: 46, height: 46)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name).font(.body.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(TimeText.short(p.duration)).environment(\.layoutDirection, .leftToRight)
                    Text("·")
                    Text(p.modifiedAt, style: .relative)
                }
                .font(.caption)
                .foregroundColor(Theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func actions(_ p: ProjectSummary) -> some View {
        Button { newName = p.name; renaming = p } label: { Label(L("Rename"), systemImage: "pencil") }
        Button { withAnimation(Theme.spring) { library.duplicate(p) } } label: { Label(L("Duplicate"), systemImage: "plus.square.on.square") }
        Button(role: .destructive) { deleting = p } label: { Label(L("Delete"), systemImage: "trash") }
    }
}

struct SettingsView: View {
    @ObservedObject private var language = LanguageManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Language")) {
                    Picker(L("Language"), selection: $language.language) {
                        Text(L("System")).tag(AppLanguage.system)
                        Text("العربية").tag(AppLanguage.ar)
                        Text("English").tag(AppLanguage.en)
                    }
                    .pickerStyle(.segmented)
                }
                Section(L("Privacy")) {
                    Label(L("All audio is processed on this iPhone. Nothing is uploaded."), systemImage: "lock.shield.fill").font(.subheadline)
                }
                Section(L("Open source")) {
                    Text(L("Mawja includes RNNoise (Xiph.Org, BSD) and the LAME MP3 encoder (LGPL).")).font(.footnote).foregroundColor(Theme.secondaryText)
                }
            }
            .navigationTitle(L("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
        }
        .environment(\.layoutDirection, language.layoutDirection)
        .preferredColorScheme(.dark)
    }
}
