import GitCore
import SwiftUI

struct PreferencesView: View {
    var body: some View {
        TabView {
            GeneralPreferences().tabItem { Label("General", systemImage: "gearshape") }
            GitPreferences().tabItem { Label("Git", systemImage: "arrow.triangle.branch") }
            PluginPreferences().tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
        }
        .frame(width: 560, height: 440)
    }
}

private struct GeneralPreferences: View {
    @AppStorage(Preferences.Key.historyLimit) private var historyLimit = Preferences.defaultHistoryLimit
    @AppStorage(Preferences.Key.pullMode) private var pullMode = Preferences.PullMode.fastForward
    @AppStorage(Preferences.Key.fetchMinutes) private var fetchMinutes = Preferences.defaultFetchMinutes
    @AppStorage(Preferences.Key.diffFontSize) private var diffFontSize = Preferences.defaultDiffFontSize

    @State private var language = AppLanguage.current

    var body: some View {
        Form {
            Picker("Language", selection: $language) {
                ForEach(AppLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: language) { language.save() }
            if language != AppLanguage.atLaunch {
                HStack {
                    Text("Relaunch Magic to apply the language.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Relaunch") { AppLanguage.relaunch() }
                }
            }
            Picker("Load history up to", selection: $historyLimit) {
                ForEach([10_000, 50_000, 100_000, 500_000], id: \.self) { Text("\($0) commits").tag($0) }
            }
            Text("Applies the next time the history is loaded.").font(.caption).foregroundStyle(.secondary)
            Picker("Pull by default with", selection: $pullMode) {
                ForEach(Preferences.PullMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Fetch in the background", selection: $fetchMinutes) {
                Text("Off").tag(0)
                ForEach([5, 15, 30, 60], id: \.self) { Text("Every \($0) minutes").tag($0) }
            }
            Stepper("Diff font size: \(Int(diffFontSize))", value: $diffFontSize, in: 9...24)
            TerminalPicker()
            Section { UpdatePreferences() }
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct GitPreferences: View {
    @AppStorage(Preferences.Key.gitPath) private var gitPath = ""
    @State private var name = ""
    @State private var email = ""
    @State private var version = ""
    @State private var message: String?
    @State private var saved = ("", "")

    var body: some View {
        Form {
            Section("Commit identity (global git configuration)") {
                TextField("Name", text: $name)
                TextField("Email", text: $email)
                HStack {
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Save") { save() }.disabled(name.isEmpty || email.isEmpty || (name, email) == saved)
                }
            }
            Section("Git executable") {
                TextField("Path", text: $gitPath, prompt: Text(GitRunner.defaultGit))
                Text(!gitPath.isEmpty && !FileManager.default.isExecutableFile(atPath: gitPath)
                     ? L("This path cannot be run, \(GitRunner.defaultGit) is used instead.") : version).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            name = (try? await GitGlobal.config("user.name")) ?? ""
            email = (try? await GitGlobal.config("user.email")) ?? ""
            saved = (name, email)
        }
        .task(id: gitPath) {
            Preferences.applyGitPath()
            let text = (try? await GitGlobal.version()) ?? L("Cannot run git")
            if !Task.isCancelled { version = text }
        }
    }

    private func save() {
        let (name, email) = (name, email)
        Task {
            do {
                try await GitGlobal.setConfig("user.name", name)
                try await GitGlobal.setConfig("user.email", email)
                saved = (name, email)
                message = L("Saved")
            } catch { message = error.localizedDescription }
        }
    }
}

private struct PluginPreferences: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plugins are programs which run with your permissions. Enable only those you trust.").font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(store.plugins) { plugin in
                    Toggle(isOn: Binding(get: { store.enabled.contains(plugin.id) }, set: { store.setEnabled(plugin, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.manifest.name).fontWeight(.medium)
                            Text(plugin.manifest.description ?? plugin.id).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(store.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if store.plugins.isEmpty, store.problems.isEmpty { Text("No plugins yet").foregroundStyle(.secondary) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("Create Template") { attempt { NSWorkspace.shared.activateFileViewerSelecting([try Plugin.createTemplate(in: PluginStore.directory)]) } }
                Button("Open Plugins Folder") {
                    attempt {
                        try FileManager.default.createDirectory(at: PluginStore.directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(PluginStore.directory)
                    }
                }
                Spacer()
                Button("Reload") { store.reload() }
            }
        }
        .padding(16)
        .onAppear { store.reload() }
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = error.localizedDescription }
        store.reload()
    }
}
