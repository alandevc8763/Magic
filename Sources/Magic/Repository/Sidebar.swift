import GitCore
import SwiftUI

struct Sidebar: View {
    @ObservedObject var store: RepoStore
    @State private var filter = ""
    @AppStorage("sidebar.tags") private var showsTags = false
    @AppStorage("sidebar.remotes") private var showsRemotes = true

    var body: some View {
        List(selection: Binding<Page?>(get: { store.section }, set: { if let section = $0 { store.section = section } })) {
            Section("Workspace") {
                Label("Changes", systemImage: "square.and.pencil").badge(store.status.changeCount).tag(Page.changes)
                Label("History", systemImage: "point.3.connected.trianglepath.dotted").tag(Page.history)
            }
            Section("Branches") { ForEach(filtered(.branch)) { branchRow($0) } }
            Section("Remotes", isExpanded: $showsRemotes) { ForEach(filtered(.remote)) { remoteRow($0) } }
            Section("Tags", isExpanded: $showsTags) {
                ForEach(filtered(.tag)) { ref in
                    row(ref, icon: "tag").contextMenu { Button("Copy Name") { copyToPasteboard(ref.name) } }
                }
            }
            TopologySections(store: store)
            if !store.stashes.isEmpty {
                Section("Stash") { ForEach(store.stashes) { stashRow($0) } }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            TextField("Filter branches and tags", text: $filter).textFieldStyle(.roundedBorder).padding(8)
        }
    }

    private func filtered(_ kind: GitRef.Kind) -> [GitRef] {
        store.refs.filter { $0.kind == kind && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)) }
    }

    private func row(_ ref: GitRef, icon: String) -> some View {
        Button { store.show(ref.target) } label: {
            Label(ref.name, systemImage: icon).fontWeight(ref.isHead ? .semibold : .regular)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(ref.name)
    }

    private func branchRow(_ ref: GitRef) -> some View {
        row(ref, icon: ref.isHead ? "checkmark.circle.fill" : "arrow.triangle.branch")
            .contextMenu {
                Group {
                    Button("Switch to This Branch") { store.perform(L("Switch Branch")) { try await $0.switchTo(branch: ref.name) } }
                    Button("Merge into Current Branch") { store.perform(L("Merge")) { try await $0.merge(ref.name) } }
                    Button("Rebase Current Branch onto This…") {
                        store.confirm(L("Rebase?"), L("The commits of the current branch are created again on top of “\(ref.name)”. Their SHAs change."), button: "Rebase") {
                            try await $0.rebase(onto: ref.name)
                        }
                    }
                    Divider()
                    Button("Delete…") {
                        store.confirm(L("Delete the branch “\(ref.name)”?"), L("Only the local branch is deleted. Git refuses to delete a branch which is not merged."), button: L("Delete")) {
                            try await $0.deleteBranch(ref.name)
                        }
                    }
                }
                .disabled(ref.isHead || store.busy != nil)
                Divider()
                Button("Copy Name") { copyToPasteboard(ref.name) }
            }
    }

    private func remoteRow(_ ref: GitRef) -> some View {
        row(ref, icon: "cloud").contextMenu {
            Button("Create Local Branch and Switch") { store.perform(L("Switch Branch")) { try await $0.switchToNewBranch(tracking: ref.name) } }
                .disabled(store.busy != nil)
            Button("Merge into Current Branch") { store.perform(L("Merge")) { try await $0.merge(ref.name) } }.disabled(store.busy != nil)
            Divider()
            Button("Copy Name") { copyToPasteboard(ref.name) }
        }
    }

    private func stashRow(_ stash: Stash) -> some View {
        Button { store.show(stash.target) } label: {
            Label(stash.message, systemImage: "tray.full").lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(stash.message)
        .contextMenu {
            Button("Apply and Remove") { store.perform(L("Apply Stash")) { try await $0.stashPop(stash) } }
            Button("Apply and Keep") { store.perform(L("Apply Stash")) { try await $0.stashApply(stash) } }
            Divider()
            Button("Delete…") {
                store.confirm(L("Delete this stash?"), stash.message + "\n" + L("It cannot be restored from here afterwards."), button: L("Delete")) { try await $0.stashDrop(stash) }
            }
        }
    }
}
