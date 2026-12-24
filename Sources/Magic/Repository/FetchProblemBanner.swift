import GitCore
import SwiftUI

/// Why fetching in the background does not work.
struct FetchProblem: Equatable {
    let message: String
    let needsSignIn: Bool
}

/// Tells that the remote branches shown are out of date, until a fetch succeeds or the message is closed.
struct FetchProblemBanner: View {
    @ObservedObject var store: RepoStore
    let problem: FetchProblem

    var body: some View {
        HStack {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
            Text(text).lineLimit(1).truncationMode(.tail).help(Text(verbatim: problem.message))
            Spacer()
            Button("Details") { store.error = problem.message }
            Button(problem.needsSignIn ? "Sign In…" : "Try Again") { store.fetch() }.disabled(store.busy != nil)
            Button { store.fetchProblem = nil } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                .buttonStyle(.borderless).help("Close")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var text: String {
        let reason = problem.needsSignIn ? L("Fetching in the background could not sign in.") : L("Fetching in the background has failed.")
        guard let date = store.lastFetch else { return reason + " " + L("The remote branches may be out of date.") }
        return reason + " " + L("The remote branches are as of \(date.formatted(date: .omitted, time: .shortened)).")
    }
}
