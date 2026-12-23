import GitCore
import SwiftUI

/// Opens a folder in the terminal app chosen in the settings.
struct TerminalButton: View {
    let folder: String
    /// Redraws the button when another app is chosen.
    @AppStorage(Preferences.Key.terminalApp) private var id = TerminalApp.defaultID

    var body: some View {
        let name = (TerminalApp(id: id) ?? TerminalApp.current)?.name ?? "Terminal"
        Button { TerminalApp.open(folder) } label: { Label("Open in \(name)", systemImage: "terminal") }
    }
}

struct TerminalPicker: View {
    @AppStorage(Preferences.Key.terminalApp) private var id = TerminalApp.defaultID
    private static let other = "other"

    var body: some View {
        let current = TerminalApp.current
        let installed = TerminalApp.installed
        Picker("Terminal", selection: Binding(get: { current?.id ?? "" }, set: { $0 == Self.other ? choose() : (id = $0) })) {
            ForEach(installed) { Text($0.name).tag($0.id) }
            if let current, !installed.contains(current) { Text(current.name).tag(current.id) }
            Divider()
            Text("Other App…").tag(Self.other)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("Choose")
        guard panel.runModal() == .OK, let chosen = panel.url.flatMap(Bundle.init(url:))?.bundleIdentifier else { return }
        id = chosen
    }
}
