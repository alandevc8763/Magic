import GitCore
import SwiftUI

struct ResetRequest: Identifiable {
    let id = UUID()
    let branch: String
    let commit: ObjectID
    let subject: String
}

/// Moves the current branch to another commit.
struct ResetSheet: View {
    @ObservedObject var store: RepoStore
    let request: ResetRequest
    @State private var mode = ResetMode.mixed
    /// `nil` until it is known.
    @State private var lost: Int?
    @State private var isUnknown = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                LabeledContent("Branch") { Text(request.branch) }
                LabeledContent("Reset to") { Text(verbatim: "\(request.commit.short)  \(request.subject)").lineLimit(1).truncationMode(.tail) }
                Picker("Your changes", selection: $mode) { ForEach(ResetMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.radioGroup)
            } header: { Text("Reset Branch") } footer: { notes.frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                // Return does not press the button when there is something to lose.
                if losesChanges {
                    Button("Discard and Reset", role: .destructive, action: reset).tint(.red).buttonStyle(.borderedProminent).disabled(store.busy != nil)
                } else if isUnknown {
                    Button("Reset Anyway", role: .destructive, action: reset).disabled(store.busy != nil)
                } else {
                    Button("Reset", action: reset).keyboardShortcut(.defaultAction).disabled(store.busy != nil || lost == nil)
                }
            }
        }
        .formStyle(.grouped).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .task {
            do { lost = try await store.repo.commitsLost(byResettingTo: request.commit) } catch { isUnknown = true }
        }
    }

    /// Untracked files are kept by git.
    private var changes: Int { Set((store.status.staged + store.status.unstaged).filter { $0.kind != .untracked }.map(\.path)).count }
    private var losesChanges: Bool { mode == .hard && changes > 0 }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isUnknown {
                Label("It could not be determined which commits leave the branch. The latest one is \(store.status.head?.short ?? ""), note it down to find them again.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).textSelection(.enabled)
            }
            if let lost, lost > 0 {
                Text("Commits leaving the branch: \(lost). The latest one is \(store.status.head?.short ?? "").").textSelection(.enabled)
            }
            if losesChanges {
                Label("Files whose uncommitted changes are discarded: \(changes)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Text("You can bring this back with Undo for 30 days.")
        }
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }

    private func reset() {
        let request = request, mode = mode
        dismiss()
        store.perform(L("Reset Branch")) { try await $0.reset(request.branch, to: request.commit, mode: mode) }
    }
}

private extension ResetMode {
    var title: String {
        switch self {
        case .soft: return L("Keep, and stage them (soft)")
        case .mixed: return L("Keep, but do not stage them (mixed)")
        case .hard: return L("Discard them (hard)")
        }
    }
}
