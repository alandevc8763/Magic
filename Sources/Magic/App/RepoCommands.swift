import GitCore
import SwiftUI

struct RepoCommands: Commands {
    @FocusedObject private var store: RepoStore?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) { Button("Check for Updates…") { UpdateStore.shared.checkNow() } }
        CommandGroup(after: .newItem) {
            Button("Show Projects") { openWindow(id: "projects") }.keyboardShortcut("0")
            Button("Clone…") { openWindow(id: "clone") }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Repo") {
            Button("Changes") { store?.section = .changes }.keyboardShortcut("1").disabled(store == nil)
            Button("History") { store?.section = .history }.keyboardShortcut("2").disabled(store == nil)
            Divider()
            Button("Refresh") { store?.refresh() }.keyboardShortcut("r").disabled(store == nil)
            Button("Fetch") { store?.perform(L("Fetch")) { try await $0.fetch() } }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(store == nil)
            Button("Pull") { store?.perform(L("Pull")) { [mode = Preferences.pullMode.core] in try await $0.pull(mode) } }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(store?.status.upstream == nil)
            Button("Push…") { store?.push() }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(store == nil)
            Divider()
            Button("Find File…") { store?.isFindingFile = true }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(store == nil)
            Button("Create Branch…") { store?.newBranch(at: nil) }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(store == nil)
        }
    }
}
