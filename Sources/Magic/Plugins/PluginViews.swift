import GitCore
import SwiftUI

struct PluginOutput: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

struct PluginOutputSheet: View {
    let output: PluginOutput
    @Environment(\.dismiss) private var dismiss
    /// Laying out megabytes of text would block the window.
    private static let maxCharacters = 100_000

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(output.title).font(.headline)
            ScrollView([.vertical, .horizontal]) {
                Text(output.text.isEmpty ? L("(no output)") : String(output.text.prefix(Self.maxCharacters)))
                    .font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            HStack {
                Spacer()
                Button("Copy") { copyToPasteboard(output.text) }
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 640, height: 420)
    }
}

/// Menu items of the enabled plugins for one context.
struct PluginMenu: View {
    @ObservedObject var store: RepoStore
    @ObservedObject private var plugins = PluginStore.shared
    let context: Plugin.Context
    var files: [String] = []

    var body: some View {
        let active = plugins.active(for: context)
        if !active.isEmpty {
            Menu("Plugins") { ForEach(active) { plugin in Button(plugin.manifest.name) { store.run(plugin, files: files) } } }
                .disabled(store.busy != nil)
        }
    }
}
