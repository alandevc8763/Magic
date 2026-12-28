import GitCore
import SwiftUI

struct RemoteRequest: Identifiable {
    let id = UUID()
    /// `nil` adds a remote.
    let name: String?
}

struct RemoteSheet: View {
    @ObservedObject var store: RepoStore
    let request: RemoteRequest
    @State private var name = ""
    @State private var url = ""
    @State private var savedURL: String?
    @Environment(\.dismiss) private var dismiss

    private var newName: String { name.trimmingCharacters(in: .whitespaces) }
    private var newURL: String { url.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        SheetLayout(title: request.name == nil ? L("Add Remote") : L("Edit Remote"),
                    subtitle: request.name ?? L("Its branches appear in the sidebar once it is fetched."), symbol: "cloud") {
            FormField("Name") { TextField("Name", text: $name, prompt: Text(verbatim: store.remotes.contains("origin") ? "backup" : "origin")) }
            FormField("Address") { TextField("Address", text: $url, prompt: Text(verbatim: "git@example.com:team/project.git")) }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(request.name == nil ? L("Add") : L("Save"), action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(newName.isEmpty || newURL.isEmpty || store.busy != nil || (request.name != nil && savedURL == nil))
        }
        .task {
            guard let old = request.name else {
                if store.remotes.isEmpty { name = "origin" }
                return
            }
            name = old
            url = (try? await store.repo.fetchURL(of: old)) ?? ""
            savedURL = url
        }
    }

    private func save() {
        let newName = newName, newURL = newURL, changed = newURL != savedURL
        dismiss()
        guard let old = request.name else {
            store.perform(L("Add Remote"), { try await $0.addRemote(newName, url: newURL) }) {
                // On its own, as the remote stays even if it cannot be reached. It starts when the first command has ended.
                Task { store.perform(L("Fetch"), usesRemote: true) { try await $0.fetch(newName) } }
            }
            return
        }
        store.perform(L("Edit Remote"), usesRemote: true, cancellable: false) { try await $0.editRemote(old, newName: newName, url: changed ? newURL : nil) }
    }
}
