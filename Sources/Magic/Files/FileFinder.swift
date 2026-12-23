import GitCore
import SwiftUI

/// Finds any tracked file, also those without changes.
struct FileFinder: View {
    @ObservedObject var store: RepoStore
    @State private var files: [String] = []
    @State private var term = ""
    @State private var selected: String?
    @Environment(\.dismiss) private var dismiss
    private static let maxShown = 200

    private var found: [String] {
        guard !term.isEmpty else { return Array(files.prefix(Self.maxShown)) }
        return Array(files.lazy.filter { $0.range(of: term, options: .caseInsensitive) != nil }.prefix(Self.maxShown))
    }

    var body: some View {
        let found = found
        let choice = selected.flatMap { found.contains($0) ? $0 : nil } ?? found.first
        VStack(spacing: 10) {
            TextField("Type a part of the path", text: $term).textFieldStyle(.roundedBorder)
            List(found, id: \.self, selection: $selected) { Text($0).lineLimit(1).truncationMode(.middle) }
            HStack {
                Text(found.count == Self.maxShown ? L("Showing the first \(Self.maxShown)") : L("\(found.count) files")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Blame") { open(choice, .blame) }.disabled(choice == nil)
                Button("History") { open(choice, .history) }.keyboardShortcut(.defaultAction).disabled(choice == nil)
            }
        }
        .padding(16).frame(width: 620, height: 420)
        .task { files = (try? await store.repo.trackedFiles()) ?? [] }
    }

    private func open(_ path: String?, _ mode: FileTarget.Mode) {
        guard let path else { return }
        dismiss()
        store.openFile(FileTarget(path: path, mode: mode))
    }
}
