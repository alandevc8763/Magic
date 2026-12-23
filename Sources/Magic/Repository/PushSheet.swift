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
    @State private var forces = false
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
                if let comparison, comparison.behind > 0 {
                    Toggle("Force push, and replace the commits on the remote", isOn: $forces)
                    if forces { replacedCommits(comparison) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                // Return never forces.
                if forces {
                    Button("Force Push", role: .destructive, action: push).tint(.red).buttonStyle(.borderedProminent)
                        .disabled(store.busy != nil || comparison?.remoteHead == nil)
                } else {
                    Button("Push", action: push).keyboardShortcut(.defaultAction).disabled(target.branch.isEmpty || store.busy != nil)
                }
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
            forces = false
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
                if comparison.behind > 0, !forces {
                    warning("The remote branch has commits you do not have: \(comparison.behind). Pull or merge them first, or the push is rejected.")
                }
            } else {
                Text(verbatim: " ")
            }
            if comparison?.isNewBranch == false, target.branch != request.branch, target != upstream {
                warning("“\(request.branch)” is pushed into the different branch “\(target.branch)”.")
            }
        }
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
    }

    private func replacedCommits(_ comparison: PushComparison) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Commits removed from \(remote)/\(target.branch): \(comparison.behind)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            ForEach(comparison.replaced, id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle) }
            if comparison.behind > comparison.replaced.count { Text(verbatim: "…").font(.caption) }
            Text("The push is rejected if somebody has pushed anything else since the last fetch.").font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func push() {
        let branch = request.branch, target = target, tracks = tracks && target != upstream, tags = pushesTags
        let replacing = forces ? comparison?.remoteHead : nil
        // Never an ordinary push in place of a forced one, nor the other way round.
        guard !forces || replacing != nil else { return }
        dismiss()
        store.perform(L("Push"), usesRemote: true) { try await $0.push(branch, to: target, setUpstream: tracks, tags: tags, replacing: replacing) }
    }
}
