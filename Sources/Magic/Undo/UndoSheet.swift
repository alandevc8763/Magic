import GitCore
import SwiftUI

/// Lists what can be undone, and tells what each step means for the current state.
struct UndoSheet: View {
    @ObservedObject var store: RepoStore
    @State private var points: [RestorePoint]?
    @State private var selection: String?
    @State private var preview: UndoPreview?
    @State private var isClearing = false
    @Environment(\.dismiss) private var dismiss

    private var selected: RestorePoint? { points?.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Undo").font(.headline)
            if let points, points.isEmpty {
                Text("Nothing to undo yet. Magic saves the state before it discards, resets, merges, rebases or commits.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(points ?? [], selection: $selection) { point in
                    HStack {
                        Text(point.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(point.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .accessibilityLabel("Undo")
                explanation.frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
            }
            Divider()
            HStack {
                Button("Clear List…") { isClearing = true }.disabled(points?.isEmpty != false || store.busy != nil)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Undo", action: undo).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || preview == nil || store.busy != nil)
            }
        }
        .padding(20).frame(width: 560, height: 440)
        .task {
            do { points = try await store.repo.restorePoints() } catch { points = []; store.error = error.localizedDescription }
            selection = points?.first?.id
        }
        .task(id: selection) {
            preview = nil
            guard let selected else { return }
            let result = try? await store.repo.previewUndo(selected)
            if !Task.isCancelled { preview = result }
        }
        .alert("Clear the list?", isPresented: $isClearing) {
            Button("Clear", role: .destructive) {
                guard let points else { return }
                dismiss()
                store.perform(L("Clear List")) { try await $0.forget(points) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("None of these steps can be undone afterwards. Your files and branches stay as they are.") }
    }

    @ViewBuilder private var explanation: some View {
        if let point = selected, let preview {
            VStack(alignment: .leading, spacing: 4) {
                if let count = point.fileCount {
                    Text("Brings back the changes of files: \(count). What you have changed in them since is replaced.")
                    if point.skippedFiles > 0 { warning("Files too big to be saved, look for them in the Trash: \(point.skippedFiles)") }
                } else if point.restoresRef {
                    Text("Creates it again, exactly as it was.")
                } else {
                    if let head = preview.head { Text("“\(point.branch ?? "HEAD")” goes back to: \(head)").lineLimit(2) } else { Text("The branch stays at the same commit.") }
                    if preview.leaving > 0 { Text("Commits leaving the branch: \(preview.leaving)") }
                    if !point.replacesFiles {
                        Text("Your files stay as they are, only what is committed and staged changes.")
                    } else if store.status.changeCount > 0 {
                        warning("Uncommitted changes are replaced by those of that time. Files changed now: \(store.status.changeCount)")
                    }
                }
                Text("The current state is saved first, so this can be undone as well. Remotes are not changed.")
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
    }

    private func undo() {
        guard let selected else { return }
        dismiss()
        store.undo(selected)
    }
}

extension RestorePoint {
    var title: String {
        let name: String
        switch kind {
        case .discard: name = L("Discard Changes")
        case .reset: name = L("Reset Branch")
        case .merge: name = L("Merge")
        case .rebase: name = "Rebase"
        case .pull: name = L("Pull")
        case .cherryPick: name = "Cherry-pick"
        case .revert: name = "Revert"
        case .commit: name = L("Commit")
        case .amend: name = L("Amend last commit")
        case .deleteBranch: name = L("Delete Branch")
        case .deleteTag: name = L("Delete Tag")
        case .dropStash: name = L("Delete Stash")
        }
        let what = detail.isEmpty ? fileCount.map { L("\($0) files") } ?? "" : detail
        let text = what.isEmpty ? name : name + ": " + what
        return isUndo ? L("Before undoing “\(text)”") : text
    }
}
