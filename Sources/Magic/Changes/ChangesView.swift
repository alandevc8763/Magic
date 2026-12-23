import GitCore
import SwiftUI

struct ChangesView: View {
    @ObservedObject var store: RepoStore

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VSplitView {
                    fileList(L("Unstaged"), store.unstagedFiles, selection: $store.unstagedSelection, action: .stage) { store.stage($0) }
                    fileList(L("Staged"), store.status.staged, selection: $store.stagedSelection, action: .unstage) { store.unstage($0) }
                }
                Divider()
                commitBox
            }
            .frame(minWidth: 280, idealWidth: 360, maxWidth: 560)
            DiffPane(diff: store.workingDiff, action: diffAction) { store.applyLines($0) }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var diffAction: StageAction? {
        guard let (file, staged) = store.currentFile, file.kind != .conflicted else { return nil }
        return staged ? .unstage : .stage
    }

    private func fileList(_ title: String, _ files: [FileChange], selection: Binding<Set<String>>, action: StageAction,
                          perform: @escaping ([FileChange]) -> Void) -> some View {
        // A conflicted file is only staged explicitly, as staging it marks the conflict as resolved.
        let safe = files.filter { $0.kind != .conflicted }
        let selected = files.filter { selection.wrappedValue.contains($0.path) }
        return VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Text("\(files.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(selected.isEmpty ? action.allTitle : action.selectedTitle) { perform(selected.isEmpty ? safe : selected) }
                    .controlSize(.small).disabled(store.busy != nil || (selected.isEmpty && safe.isEmpty))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            List(files, selection: selection) { FileRow(file: $0) }
                .contextMenu(forSelectionType: String.self) { paths in
                    let chosen = files.filter { paths.contains($0.path) }
                    if !chosen.isEmpty { fileMenu(chosen, action: action, perform: perform) }
                } primaryAction: { paths in
                    perform(files.filter { paths.contains($0.path) && $0.kind != .conflicted })
                }
        }
        .frame(minHeight: 100)
    }

    @ViewBuilder private func fileMenu(_ files: [FileChange], action: StageAction, perform: @escaping ([FileChange]) -> Void) -> some View {
        let conflicts = files.filter { $0.kind == .conflicted }
        if conflicts.isEmpty {
            Button(action.title) { perform(files) }
            if action == .stage { Button("Discard Changes…") { store.discard(files) } }
        } else if files.count == 1 {
            Button("Use Current Version (Ours)") { store.perform(L("Resolve Conflict")) { try await $0.resolve(files[0], useOurs: true) } }
            Button("Use Incoming Version (Theirs)") { store.perform(L("Resolve Conflict")) { try await $0.resolve(files[0], useOurs: false) } }
            Button("Mark as Resolved") { perform(files) }
        }
        Divider()
        if files.count == 1, files[0].kind != .untracked {
            // The old name of a staged rename is the one with a history.
            FileInspectionButtons(store: store, path: files[0].originalPath ?? files[0].path, canBlame: files[0].kind != .deleted && files[0].originalPath == nil)
        }
        PluginMenu(store: store, context: .file, files: files.map(\.path))
        Divider()
        Button("Open") { files.forEach { NSWorkspace.shared.open(url($0)) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files.map(url)) }
        Button("Copy Path") { copyToPasteboard(files.map(\.path).joined(separator: "\n")) }
    }

    private func url(_ file: FileChange) -> URL { store.repo.root.appendingPathComponent(file.path) }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $store.message)
                .font(.body.monospaced()).frame(height: 96)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
                .overlay(alignment: .topLeading) {
                    if store.message.isEmpty {
                        Text("Commit message").foregroundStyle(.tertiary).padding(.leading, 6).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Commit message")
            HStack {
                Toggle("Amend last commit", isOn: $store.amend).disabled(store.status.head == nil || store.operation != nil)
                Spacer()
                Button("Commit") { store.commit() }
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(!store.canCommit)
                    .help("Commit the staged changes (⌘↩)")
            }
        }
        .padding(10)
    }
}
