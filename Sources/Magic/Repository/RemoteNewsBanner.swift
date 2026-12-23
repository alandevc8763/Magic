import GitCore
import SwiftUI

/// Tells that a fetch has brought new commits, until they are pulled or the message is closed.
struct RemoteNewsBanner: View {
    @ObservedObject var store: RepoStore
    private static let limit = 3
    /// The upstream of the current branch comes first.
    private var news: [RemoteBranchChange] {
        store.remoteNews.filter { $0.name == store.status.upstream } + store.remoteNews.filter { $0.name != store.status.upstream }
    }

    var body: some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            Text("New on the remote: \(summary)").lineLimit(1).truncationMode(.tail)
                .help(Text(verbatim: news.map(describe).joined(separator: "\n")))
            Spacer()
            if let first = news.first {
                Button("Show") { store.show(first.target) }
            }
            if store.status.behind > 0, store.remoteNews.contains(where: { $0.name == store.status.upstream }) {
                Button("Pull") { store.pull(Preferences.pullMode) }.disabled(store.busy != nil)
            }
            Button { store.remoteNews = [] } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                .buttonStyle(.borderless).help("Close")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.blue.opacity(0.12))
    }

    private var summary: String {
        let names = news.prefix(Self.limit).map(describe).joined(separator: ", ")
        let more = news.count - Self.limit
        return more > 0 ? names + " +\(more)" : names
    }

    private func describe(_ change: RemoteBranchChange) -> String {
        change.isNewBranch ? L("\(change.name) (new branch)") : "\(change.name) (\(change.newCommits))"
    }
}
