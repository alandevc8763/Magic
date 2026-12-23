import GitCore
import SwiftUI

enum Recents {
    private static let key = "recentRepositories"
    static var paths: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ path: String) { UserDefaults.standard.set(Array(([path] + paths.filter { $0 != path }).prefix(15)), forKey: key) }
    static func remove(_ path: String) { UserDefaults.standard.set(paths.filter { $0 != path }, forKey: key) }
}

@MainActor
struct RootView: View {
    @Binding var path: String?
    @State private var store: RepoStore?
    @State private var error: String?
    @State private var recents = Recents.paths
    @Environment(\.openWindow) private var openWindow
    /// A path on the command line applies to the first window only.
    private static var launchPath = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }

    var body: some View {
        Group {
            if let store {
                RepoView(store: store, open: { choose() }, openPath: { openWindow(id: "repo", value: $0) })
            } else if path != nil, error == nil {
                ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                welcome
            }
        }
        .task(id: path) { await load() }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
            Text(verbatim: "Magic").font(.largeTitle.bold())
            Text("Git for your Mac").foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).multilineTextAlignment(.center).textSelection(.enabled) }
            Button("Open Repository…", action: { choose() }).keyboardShortcut("o").controlSize(.large).buttonStyle(.borderedProminent)
            Button("Clone…") { openWindow(id: "clone") }.controlSize(.large)
            if !recents.isEmpty {
                List(recents, id: \.self) { item in
                    Button { error = nil; path = item } label: {
                        VStack(alignment: .leading) {
                            Text(URL(fileURLWithPath: item).lastPathComponent).fontWeight(.medium)
                            Text((item as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Remove from List") { Recents.remove(item); recents = Recents.paths } }
                }
                .frame(width: 460).frame(maxHeight: 280).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        // SwiftUI cancels and restarts the task while it restores a window. Only the last run may change the state.
        guard !Task.isCancelled else { return }
        if let launch = Self.launchPath {
            Self.launchPath = nil
            if path != launch {
                path = launch
                return
            }
        }
        guard let path else { return }
        do {
            let repo = try await GitRepository.open(URL(fileURLWithPath: path))
            guard !Task.isCancelled else { return }
            error = nil
            Recents.add(repo.root.path)
            let store = RepoStore(repo: repo)
            self.store = store
            #if UITEST
            UITest.start(store)
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            self.error = L("Cannot open \(path)") + "\n" + error.localizedDescription
            self.path = nil
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Open")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A window which already shows a repository stays as it is, the other one opens in a tab.
        if store == nil { error = nil; path = url.path } else { openWindow(id: "repo", value: url.path) }
    }
}
