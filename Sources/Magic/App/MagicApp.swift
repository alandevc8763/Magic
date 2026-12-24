import GitCore
import SwiftUI

@main
enum Main {
    static func main() {
        // Git and ssh start this program to ask a question.
        AskPassServer.answerIfAsked()
        MagicApp.main()
    }
}

struct MagicApp: App {
    init() {
        Preferences.applyGitPath()
        AppLanguage.atLaunch = .current
        UpdateStore.shared.start()
    }

    var body: some Scene {
        WindowGroup(id: "repo", for: String.self) { $path in
            RootView(path: $path).frame(minWidth: 900, minHeight: 560).background(TabJoiner())
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            SidebarCommands()
            RepoCommands()
        }
        Window("Projects", id: "projects") { ProjectsWindow() }.defaultSize(width: 760, height: 520)
        Window("Clone", id: "clone") { CloneWindow() }.windowResizability(.contentSize)
        Settings { PreferencesView() }
    }
}

struct CloneWindow: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    var body: some View {
        CloneView { path in
            openWindow(id: "repo", value: path)
            dismissWindow(id: "clone")
        }
    }
}
