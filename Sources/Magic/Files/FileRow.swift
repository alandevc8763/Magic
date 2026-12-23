import GitCore
import SwiftUI

struct FileInspectionButtons: View {
    @ObservedObject var store: RepoStore
    let path: String
    var revision: ObjectID?
    let canBlame: Bool

    var body: some View {
        Button("File History") { store.openFile(FileTarget(path: path, mode: .history, revision: revision)) }
        Button("Blame") { store.openFile(FileTarget(path: path, mode: .blame, revision: revision)) }.disabled(!canBlame)
    }
}

struct FileRow: View {
    let file: FileChange

    var body: some View {
        HStack(spacing: 6) {
            Text(file.kind == .conflicted ? "!" : file.kind.rawValue).font(.caption.monospaced().bold()).foregroundStyle(color).frame(width: 14)
            Text(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path).lineLimit(1).truncationMode(.middle)
        }
        .help(file.path)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(name): \(file.path)")
    }

    private var color: Color {
        switch file.kind {
        case .added, .untracked, .copied: return .green
        case .deleted, .conflicted: return .red
        case .renamed: return .blue
        case .modified, .typeChanged: return .orange
        }
    }
    private var name: String {
        switch file.kind {
        case .added: return L("Added")
        case .untracked: return L("Untracked")
        case .copied: return L("Copied")
        case .deleted: return L("Deleted")
        case .conflicted: return L("Conflict")
        case .renamed: return L("Renamed")
        case .modified: return L("Modified")
        case .typeChanged: return L("Type changed")
        }
    }
}
