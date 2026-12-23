import GitCore
import SwiftUI

@MainActor
struct RootView: View {
    @Binding var path: String?
    @State private var store: RepoStore?
    @State private var error: String?
    @Environment(\.openWindow) private var openWindow
    /// A path on the command line applies to the first window only.
    private static var launchPath = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }

    var body: some View {
        Group {
            if let store {
                RepoView(store: store, openPath: { openWindow(id: "repo", value: $0) })
            } else if path != nil, error == nil {
                ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProjectsView(error: error) { error = nil; path = $0 }
            }
        }
        .task(id: path) { await load() }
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
            ProjectList.shared.add(repo.root.path)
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
}
