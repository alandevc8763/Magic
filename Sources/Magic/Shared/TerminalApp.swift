import AppKit
import GitCore

/// The app which opens a folder in a terminal.
struct TerminalApp: Hashable, Identifiable {
    /// Bundle identifier.
    let id: String
    let url: URL
    var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }

    static let defaultID = "com.apple.Terminal"
    /// Offered in the settings if they are installed. Any other app can be chosen there, too.
    private static let known = [defaultID, "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.cmuxterm.app",
                                "net.kovidgoyal.kitty", "com.github.wez.wezterm", "org.alacritty", "co.zeit.hyper", "org.tabby"]

    init?(id: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        self.id = id
        self.url = url
    }

    static var installed: [TerminalApp] { known.compactMap(TerminalApp.init) }
    /// The chosen app, or Terminal if that has been removed.
    static var current: TerminalApp? { TerminalApp(id: Preferences.terminalApp) ?? TerminalApp(id: defaultID) }

    /// These do not open a folder they are given, only one in their arguments.
    static func arguments(for id: String, folder: String) -> [String]? {
        switch id {
        case "org.alacritty": return ["--working-directory", folder]
        case "com.github.wez.wezterm": return ["start", "--cwd", folder]
        default: return nil
        }
    }

    @MainActor static func open(_ folder: String) {
        guard let app = current else { return }
        #if UITEST
        if let instead = UITest.openTerminal { return instead(folder) }
        #endif
        let configuration = NSWorkspace.OpenConfiguration()
        let name = app.name
        let finished: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in
            guard let reason = error?.localizedDescription else { return }
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = L("\(name) could not be opened.")
                alert.informativeText = reason
                alert.runModal()
            }
        }
        if let arguments = arguments(for: app.id, folder: folder) {
            configuration.arguments = arguments
            // Arguments are ignored by an instance which is running already.
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: app.url, configuration: configuration, completionHandler: finished)
        } else {
            NSWorkspace.shared.open([URL(fileURLWithPath: folder, isDirectory: true)], withApplicationAt: app.url, configuration: configuration, completionHandler: finished)
        }
    }
}
