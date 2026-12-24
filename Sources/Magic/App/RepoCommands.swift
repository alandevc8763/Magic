import AppKit
import GitCore
import SwiftUI

/// The items of the Repo menu are never disabled: macOS applies that to a menu only when it is opened, so that the
/// shortcuts would stay dead after a repository has loaded. They look for the repository when they are used instead.
struct RepoCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    @MainActor var body: some Commands {
        CommandGroup(after: .appInfo) { Button("Check for Updates…") { UpdateStore.shared.checkNow() } }
        CommandGroup(after: .newItem) {
            Button("Show Projects") { openWindow(id: "projects") }.keyboardShortcut("0")
            Button("Clone…") { openWindow(id: "clone") }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Repo") {
            Button("Changes") { run { $0.section = .changes } }.keyboardShortcut("1")
            Button("History") { run { $0.section = .history } }.keyboardShortcut("2")
            Divider()
            Button("Refresh") { run { $0.refresh() } }.keyboardShortcut("r")
            Button("Undo…") { run { $0.isUndoing = true } }.keyboardShortcut("z", modifiers: [.command, .option])
            Button("Cancel Command") { run { $0.cancel() } }.keyboardShortcut(".", modifiers: .command)
            Button("Fetch") { run { $0.fetch() } }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Pull") {
                run { store in
                    guard store.status.upstream != nil else { return NSSound.beep() }
                    store.pull(Preferences.pullMode)
                }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Push…") { run { $0.push() } }.keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Find File…") { run { $0.isFindingFile = true } }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Open in Terminal") { run { TerminalApp.open($0.repo.root.path) } }.keyboardShortcut("t", modifiers: [.command, .control])
            Button("Create Branch…") { run { $0.newBranch(at: nil) } }.keyboardShortcut("b", modifiers: [.command, .shift])
        }
    }

    @MainActor private func run(_ action: (RepoStore) -> Void) {
        // Without a repository, or while a sheet waits for an answer, there is nothing to do.
        guard let store = ActiveRepo.shared.store, NSApp.keyWindow?.sheetParent == nil else { return NSSound.beep() }
        action(store)
    }
}
