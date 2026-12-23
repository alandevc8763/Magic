import GitCore
import SwiftUI

struct CommitDetailView: View {
    @ObservedObject var store: RepoStore

    var body: some View {
        if let details = store.details {
            HSplitView {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(details.message.trimmingCharacters(in: .whitespacesAndNewlines)).font(.callout)
                            Text(details.author).font(.caption).foregroundStyle(.secondary)
                            Text(details.id.description).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    .frame(maxHeight: 130)
                    Divider()
                    List(details.files, selection: $store.selectedCommitFile) { file in
                        FileRow(file: file).contextMenu {
                            FileInspectionButtons(store: store, path: file.path, revision: details.id, canBlame: file.kind != .deleted)
                            PluginMenu(store: store, context: .file, files: [file.path])
                        }
                    }
                }
                .frame(minWidth: 220, idealWidth: 320, maxWidth: 520)
                DiffPane(diff: store.commitDiff, action: nil) { _ in }
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            Text("Select a commit to see its contents").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
