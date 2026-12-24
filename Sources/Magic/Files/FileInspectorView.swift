import GitCore
import SwiftUI

struct FileTarget: Hashable {
    enum Mode: Hashable { case history, blame }
    var path: String
    var mode: Mode
    /// Version shown by blame, `nil` for the working tree.
    var revision: ObjectID?
}

/// History and blame of a single file.
@MainActor
struct FileInspectorView: View {
    @ObservedObject var store: RepoStore
    let target: FileTarget
    @AppStorage(Preferences.Key.ignoresSpace) private var ignoresSpace = false
    @State private var history: [FileRevision] = []
    @State private var selected: ObjectID?
    @State private var diff: FileDiff?
    @State private var blame: Blame?
    @State private var selectedLine: Int?
    @State private var isLoading = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { store.goBack() } label: { Label("Back", systemImage: "chevron.left") }.keyboardShortcut("[")
                Picker("View", selection: Binding(get: { target.mode }, set: { mode in
                    var next = target
                    next.mode = mode
                    store.replaceFile(next)
                })) {
                    Text("History").tag(FileTarget.Mode.history)
                    Text("Blame").tag(FileTarget.Mode.blame)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Text(target.path).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if target.mode == .blame { Text(target.revision.map { L("Version \($0.short)") } ?? L("Working tree")).foregroundStyle(.secondary) }
                if isLoading { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(8)
            Divider()
            if let problem {
                Text(problem).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if target.mode == .history {
                historyView
            } else {
                blameView
            }
        }
        .task(id: LoadKey(target: target, head: store.status.head)) { await load() }
        .task(id: DiffKey(id: selected, ignoresSpace: ignoresSpace)) { await loadDiff() }
    }

    private struct DiffKey: Hashable { let id: ObjectID?, ignoresSpace: Bool }
    private struct LoadKey: Hashable { let target: FileTarget, head: ObjectID? }

    private var historyView: some View {
        HSplitView {
            List(history, selection: $selected) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.commit.subject).lineLimit(1)
                    HStack {
                        Text(item.commit.author).lineLimit(1)
                        Spacer()
                        Text(item.commit.date, format: .dateTime.year().month().day()).monospacedDigit()
                        Text(item.commit.id.short).monospaced()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let original = item.change.originalPath {
                        Text("Formerly \(original)").font(.caption).foregroundStyle(.blue).lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.vertical, 2)
                .contextMenu {
                    Button("Show in History") { store.show(item.id) }
                    Button("Blame This Version") { store.openFile(FileTarget(path: item.change.path, mode: .blame, revision: item.id)) }
                        .disabled(item.change.kind == .deleted)
                    Button("Copy SHA") { copyToPasteboard(item.id.description) }
                }
            }
            .accessibilityLabel("File History")
            .frame(minWidth: 280, idealWidth: 400, maxWidth: 600)
            DiffPane(diff: diff, action: nil) { _ in }.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var blameView: some View {
        VStack(spacing: 0) {
            BlameTable(blame: blame, selection: $selectedLine)
            if let blame, let line = selectedLine, blame.lines.indices.contains(line) {
                let commit = blame.commits[blame.lines[line].commit]
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(commit.isUncommitted ? L("Uncommitted changes") : commit.summary).lineLimit(1)
                        if !commit.isUncommitted {
                            Text(verbatim: [commit.author, commit.date.formatted(date: .abbreviated, time: .shortened), commit.id.short].joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Show in History") { store.show(commit.id) }.disabled(commit.isUncommitted)
                    Button("Blame Before This Change") {
                        if let previous = commit.previous, let path = commit.previousPath {
                            store.openFile(FileTarget(path: path, mode: .blame, revision: previous))
                        }
                    }
                    .disabled(commit.previous == nil).help("Blame the version before this commit")
                }
                .padding(8)
            }
        }
    }

    private func load() async {
        isLoading = true
        problem = nil
        do {
            switch target.mode {
            case .history:
                let result = try await store.repo.fileHistory(target.path)
                guard !Task.isCancelled else { return }
                history = result
                if !result.contains(where: { $0.id == selected }) { selected = result.first?.id }
                if result.isEmpty { problem = L("This file has never been committed") }
            case .blame:
                selectedLine = nil
                let result = try await store.repo.blame(target.path, at: target.revision)
                guard !Task.isCancelled else { return }
                blame = result
            }
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
        isLoading = false
    }

    private func loadDiff() async {
        guard let item = history.first(where: { $0.id == selected }) else { diff = nil; return }
        let result = try? await store.repo.diff(of: item.change, in: item.id, ignoringSpace: ignoresSpace)
        if !Task.isCancelled { diff = result }
    }
}
