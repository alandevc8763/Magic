import GitCore
import SwiftUI

struct OperationBanner: View {
    @ObservedObject var store: RepoStore
    let operation: OngoingOperation

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(store.status.conflicts.isEmpty ? "In progress: \(operation.rawValue)" : "In progress: \(operation.rawValue), conflicts: \(store.status.conflicts.count)")
            Spacer()
            if store.section != .changes { Button("Show Changes") { store.section = .changes } }
            Button("Continue") { store.perform(L("Continue")) { [operation] in try await $0.resume(operation) } }
                .disabled(store.busy != nil || !store.status.conflicts.isEmpty)
            Button("Abort…") {
                store.confirm(L("Abort \(operation.rawValue)?"), L("Everything returns to the state before it began. Conflicts resolved since then are lost."), button: L("Abort")) { [operation] in
                    try await $0.abort(operation)
                }
            }
            .disabled(store.busy != nil)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}
