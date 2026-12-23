import GitCore
import SwiftUI

struct HistoryView: View {
    @ObservedObject var store: RepoStore

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                HStack {
                    Picker("Scope", selection: $store.allBranches) {
                        Text("All Branches").tag(true)
                        Text("Current Branch").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if store.isLoadingHistory { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(count).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    TextField("Search subject, author or SHA", text: $store.search).textFieldStyle(.roundedBorder).frame(width: 220)
                }
                .padding(8)
                Divider()
                HistoryTable(store: store)
            }
            .frame(minHeight: 160, idealHeight: 420)
            CommitDetailView(store: store).frame(minHeight: 140, idealHeight: 300)
        }
    }

    private var count: String {
        if let matches = store.matches { return L("\(matches.count) matches") }
        return store.rows.count >= store.historyLimit ? L("Latest \(store.rows.count) commits") : L("\(store.rows.count) commits")
    }
}
