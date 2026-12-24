import GitCore
import SwiftUI

/// Sidebar sections of submodules and worktrees.
struct TopologySections: View {
    @ObservedObject var store: RepoStore
    @AppStorage("sidebar.submodules") private var showsSubmodules = true
    @AppStorage("sidebar.worktrees") private var showsWorktrees = true

    var body: some View {
        Section("Submodules", isExpanded: $showsSubmodules) {
            ForEach(store.submodules) { submoduleRow($0) }
            Menu("Manage Submodules") {
                Button("Add Submodule…") { store.topologyPrompt = TwoFieldPrompt(kind: .submodule) }
                Button("Initialize and Update All") { store.perform(L("Update Submodule"), usesRemote: true) { try await $0.updateSubmodule(nil) } }.disabled(store.submodules.isEmpty)
                Button("Sync URLs") { store.perform(L("Sync Submodules")) { try await $0.syncSubmodules() } }.disabled(store.submodules.isEmpty)
            }
            .menuStyle(.borderlessButton).foregroundStyle(.secondary).disabled(store.busy != nil)
        }
        Section("Worktrees", isExpanded: $showsWorktrees) {
            ForEach(store.worktrees) { worktreeRow($0) }
            Menu("Manage Worktrees") {
                Button("Create Worktree…") { store.topologyPrompt = TwoFieldPrompt(kind: .worktree) }
                Button("Prune Missing") { store.perform(L("Prune Worktrees")) { try await $0.pruneWorktrees() } }
                    .disabled(!store.worktrees.contains(where: \.isMissing))
            }
            .menuStyle(.borderlessButton).foregroundStyle(.secondary).disabled(store.busy != nil)
        }
    }

    private func submoduleRow(_ module: Submodule) -> some View {
        let state: String
        switch module.state {
        case .current: state = ""
        case .notInitialized: state = L("Not initialized")
        case .differentCommit: state = L("Different commit")
        case .conflicted: state = L("Conflict")
        }
        let path = store.repo.root.appendingPathComponent(module.path).path
        return Label { HStack { Text(module.path).lineLimit(1).truncationMode(.middle); Spacer(); Text(state).font(.caption).foregroundStyle(.orange) } }
            icon: { Image(systemName: "shippingbox") }
            .help(Text(verbatim: "\(module.path) · \(module.commit.short)"))
            .contextMenu {
                Button("Open in New Tab") { store.openRepository?(path) }.disabled(module.state == .notInitialized)
                TerminalButton(folder: path).disabled(module.state == .notInitialized)
                Button("Initialize and Update") { store.perform(L("Update Submodule"), usesRemote: true) { try await $0.updateSubmodule(module) } }.disabled(store.busy != nil)
                Divider()
                Button("Remove…") {
                    store.confirm(L("Remove the submodule “\(module.path)”?"), L("It is deleted from the working tree and the change is staged, so it takes effect with the next commit. Git refuses if it has uncommitted changes."), button: L("Remove")) {
                        try await $0.removeSubmodule(module)
                    }
                }
                .disabled(store.busy != nil)
            }
    }

    private func worktreeRow(_ tree: Worktree) -> some View {
        let isCurrent = URL(fileURLWithPath: tree.path).standardizedFileURL == store.repo.root.standardizedFileURL
        return Label { HStack {
            Text(tree.branch ?? tree.head?.short ?? "").fontWeight(isCurrent ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
            Spacer()
            if tree.isMissing { Text("Missing").font(.caption).foregroundStyle(.orange) }
        } } icon: { Image(systemName: tree.isMain ? "house" : "folder") }
            .help(tree.path)
            .contextMenu {
                Button("Open in New Tab") { store.openRepository?(tree.path) }.disabled(isCurrent || tree.isMissing)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path)]) }.disabled(tree.isMissing)
                TerminalButton(folder: tree.path).disabled(tree.isMissing)
                Divider()
                Button("Remove…") {
                    store.confirm(L("Remove this worktree?"), L("The folder \(tree.path) is deleted, the branch is kept. Git refuses if there are uncommitted changes."), button: L("Remove")) {
                        try await $0.removeWorktree(tree)
                    }
                }
                .disabled(isCurrent || tree.isMain || tree.isLocked || store.busy != nil)
            }
    }
}
