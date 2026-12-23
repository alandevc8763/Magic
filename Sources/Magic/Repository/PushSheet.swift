import GitCore
import SwiftUI

struct PushRequest: Identifiable {
    let id = UUID()
    let branch: String
    let target: PushTarget
}

/// Selects the remote and its branch to push the current branch to.
struct PushSheet: View {
    @ObservedObject var store: RepoStore
    let request: PushRequest
    @State private var remote: String
    /// `nil` while a new name is typed.
    @State private var existing: String?
    @State private var newName = ""
    @State private var tracks: Bool
    @State private var pushesTags = false
    @State private var url = ""
    @State private var comparison: PushComparison?
    @Environment(\.dismiss) private var dismiss

    init(store: RepoStore, request: PushRequest) {
        self.store = store
        self.request = request
        _remote = State(initialValue: request.target.remote)
        _existing = State(initialValue: request.target.branch)
        _tracks = State(initialValue: store.status.upstream == nil)
    }

    private var upstream: PushTarget? { store.status.upstream.flatMap { PushTarget(upstream: $0, remotes: store.remotes) } }
    private var target: PushTarget { PushTarget(remote: remote, branch: existing ?? newName.trimmingCharacters(in: .whitespaces)) }

    private var remoteBranches: [String] {
        store.refs.filter { $0.kind == .remote }.compactMap { PushTarget(upstream: $0.name, remotes: store.remotes) }
            .filter { $0.remote == remote }.map(\.branch)
    }

    /// Branches which do not exist on the remote yet, but are likely to be wanted.
    private var suggestions: [String] {
        var names = [request.branch]
        if let existing, existing != request.branch { names.insert(existing, at: 0) }
        return names.filter { !remoteBranches.contains($0) }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Local branch") { Text(request.branch).textSelection(.enabled) }
                Picker("Remote", selection: $remote) { ForEach(store.remotes, id: \.self) { Text($0).tag($0) } }
                    .onChange(of: remote) { existing = upstream?.remote == remote ? upstream?.branch : request.branch }
                LabeledContent("Address") { Text(url).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                Picker("Remote branch", selection: $existing) {
                    ForEach(suggestions, id: \.self) { Text("\($0) (new)").tag(String?.some($0)) }
                    ForEach(remoteBranches, id: \.self) { Text($0).tag(String?.some($0)) }
                    Divider()
                    Text("Other name…").tag(String?.none)
                }
                if existing == nil { TextField("New branch name", text: $newName) }
            } header: { Text("Push") } footer: { summary.frame(maxWidth: .infinity, alignment: .leading) }
            Section {
                Toggle("Use as upstream for pull and push", isOn: target == upstream ? .constant(true) : $tracks).disabled(target == upstream)
                Toggle("Push all tags", isOn: $pushesTags)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Push", action: push).keyboardShortcut(.defaultAction).disabled(target.branch.isEmpty || store.busy != nil)
            }
        }
        .formStyle(.grouped).frame(width: 520).fixedSize(horizontal: false, vertical: true)
        .task(id: remote) {
            url = ""
            let address = try? await store.repo.pushURL(of: remote)
            if !Task.isCancelled { url = address ?? "" }
        }
        .task(id: target) {
            comparison = nil
            guard !target.branch.isEmpty else { return }
            let result = try? await store.repo.comparePush(of: request.branch, to: target)
            if !Task.isCancelled { comparison = result }
        }
    }

    @ViewBuilder private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let comparison {
                if comparison.isNewBranch {
                    Text("Creates a new branch on \(remote).")
                } else if comparison.ahead == 0, comparison.behind == 0 {
                    Text("The remote branch is up to date.")
                }
                if comparison.ahead > 0 { Text("Commits to push: \(comparison.ahead)") }
                if comparison.behind > 0 {
                    warning("The remote branch has commits you do not have: \(comparison.behind). Pull or merge them first, or the push is rejected.")
                }
            } else {
                Text(verbatim: " ")
            }
            if comparison?.isNewBranch == false, target.branch != request.branch, target != upstream {
                warning("“\(request.branch)” is pushed into the different branch “\(target.branch)”.")
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func push() {
        let branch = request.branch, target = target, tracks = tracks && target != upstream, tags = pushesTags
        dismiss()
        store.perform(L("Push")) { try await $0.push(branch, to: target, setUpstream: tracks, tags: tags) }
    }
}
