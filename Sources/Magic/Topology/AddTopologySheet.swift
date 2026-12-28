import GitCore
import SwiftUI

struct TwoFieldPrompt: Identifiable {
    enum Kind { case submodule, worktree }
    let kind: Kind
    var id: Kind { kind }
}

struct AddTopologySheet: View {
    @ObservedObject var store: RepoStore
    let kind: TwoFieldPrompt.Kind
    @State private var first = ""
    @State private var path = ""
    @State private var createsBranch = true
    @Environment(\.dismiss) private var dismiss

    /// Branches which are checked out somewhere cannot be used again.
    private var branches: [String] {
        let used = Set(store.worktrees.compactMap(\.branch))
        return store.refs.filter { $0.kind == .branch && !used.contains($0.name) }.map(\.name)
    }

    var body: some View {
        SheetLayout(title: kind == .submodule ? L("Add Submodule") : L("Create Worktree"),
                    subtitle: kind == .submodule ? L("Another repository inside of this one.") : L("A second folder with another branch checked out."),
                    symbol: kind == .submodule ? "shippingbox" : "folder.badge.plus") {
            if kind == .submodule {
                FormField("Submodule URL") { TextField("Submodule URL", text: $first, prompt: Text(verbatim: "https://example.com/team/library.git")) }
                FormField("Path in the repository") {
                    TextField("Path in the repository", text: $path, prompt: Text(verbatim: first.isEmpty ? "library" : CloneOptions.directoryName(for: first)))
                }
            } else {
                if createsBranch { FormField("New branch name") { TextField("New branch name", text: $first, prompt: Text(verbatim: "feature/search")) } } else {
                    FormField("Branch") { Picker("Branch", selection: $first) { ForEach(branches, id: \.self) { Text($0).tag($0) } } }
                }
                Toggle("Create a new branch", isOn: $createsBranch).onChange(of: createsBranch) { first = createsBranch ? "" : branches.first ?? "" }
                FormNote {
                    Label { Text((worktreePath as NSString).abbreviatingWithTildeInPath + (first.isEmpty ? "…" : "")).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "folder") }
                        .help(worktreePath).accessibilityLabel(Text("Folder"))
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add", action: add).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(first.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    /// Next to the repository, as a worktree inside of it would show up as an untracked directory.
    private var worktreePath: String {
        let main = store.worktrees.first.map { URL(fileURLWithPath: $0.path) } ?? store.repo.root
        return main.deletingLastPathComponent()
            .appendingPathComponent(main.lastPathComponent + "-" + first.replacingOccurrences(of: "/", with: "-")).path
    }

    private func add() {
        let first = first.trimmingCharacters(in: .whitespaces), path = path.trimmingCharacters(in: .whitespaces)
        let target = worktreePath, createsBranch = createsBranch
        dismiss()
        switch kind {
        case .submodule: store.perform(L("Add Submodule"), usesRemote: true) { try await $0.addSubmodule(url: first, path: path) }
        case .worktree: store.perform(L("Create Worktree")) { try await $0.addWorktree(at: target, branch: first, createsBranch: createsBranch) }
        }
    }
}
