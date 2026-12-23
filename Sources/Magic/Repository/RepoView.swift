import GitCore
import SwiftUI

struct RepoView: View {
    @StateObject var store: RepoStore
    let open: @MainActor () -> Void
    let openPath: @MainActor (String) -> Void
    @AppStorage(Preferences.Key.pullMode) private var pullMode = Preferences.PullMode.fastForward

    var body: some View {
        NavigationSplitView {
            Sidebar(store: store).navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if let operation = store.operation { OperationBanner(store: store, operation: operation) }
                switch store.section {
                case .changes: ChangesView(store: store)
                case .history: HistoryView(store: store)
                case .file(let target): FileInspectorView(store: store, target: target)
                }
            }
        }
        .navigationTitle(store.repo.root.lastPathComponent)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .focusedSceneObject(store)
        .alert("Something Went Wrong", isPresented: present($store.error), presenting: store.error) { _ in
            Button("OK") {}
        } message: { Text($0) }
        .alert(store.confirmation?.title ?? "", isPresented: present($store.confirmation), presenting: store.confirmation) { item in
            Button(item.button, role: .destructive) { item.action() }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $store.prompt) { NameSheet(prompt: $0) }
        .sheet(item: $store.topologyPrompt) { AddTopologySheet(store: store, kind: $0.kind) }
        .sheet(item: $store.rebasePlan) { RebaseView(store: store, plan: $0) }
        .sheet(item: $store.pluginOutput) { PluginOutputSheet(output: $0) }
        .sheet(isPresented: $store.isFindingFile) { FileFinder(store: store) }
        .onAppear { store.openRepository = openPath }
    }

    private var subtitle: String {
        var text = store.status.branch ?? store.status.head.map { L("Detached HEAD: \($0.short)") } ?? ""
        if store.status.ahead > 0 { text += "  ↑\(store.status.ahead)" }
        if store.status.behind > 0 { text += "  ↓\(store.status.behind)" }
        return text
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let busy = store.busy {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(busy).font(.callout).foregroundStyle(.secondary) }
            }
            Button { store.perform(L("Fetch")) { try await $0.fetch() } } label: { Label("Fetch", systemImage: "arrow.triangle.2.circlepath") }
                .help("Fetch from all remotes").disabled(store.busy != nil || store.remotes.isEmpty)
            Menu {
                ForEach(Preferences.PullMode.allCases, id: \.self) { mode in
                    Button(mode.title) { store.perform(L("Pull")) { try await $0.pull(mode.core) } }
                }
            } label: { Label("Pull", systemImage: "arrow.down.circle") } primaryAction: {
                store.perform(L("Pull")) { [mode = pullMode.core] in try await $0.pull(mode) }
            }
            .help("Pull: \(pullMode.title)").disabled(store.busy != nil || store.status.upstream == nil)
            Button { store.push() } label: { Label("Push", systemImage: "arrow.up.circle") }
                .help("Push the current branch").disabled(store.busy != nil || store.remotes.isEmpty)
            Button { store.newBranch(at: nil) } label: { Label("Branch", systemImage: "arrow.triangle.branch") }
                .help("Create Branch").disabled(store.busy != nil)
            Button { store.newStash() } label: { Label("Stash", systemImage: "tray.and.arrow.down") }
                .help("Stash changes").disabled(store.busy != nil || store.status.changeCount == 0)
            Button { store.isFindingFile = true } label: { Label("Find File", systemImage: "doc.text.magnifyingglass") }
                .help("Find a file to see its history or blame (⇧⌘O)")
            PluginToolbarMenu(store: store)
            Button { open() } label: { Label("Open", systemImage: "folder") }.help("Open another repository")
        }
    }
}

private struct PluginToolbarMenu: View {
    @ObservedObject var store: RepoStore
    @ObservedObject private var plugins = PluginStore.shared
    var body: some View {
        let active = plugins.active(for: .repository)
        if !active.isEmpty {
            Menu {
                ForEach(active) { plugin in Button(plugin.manifest.name) { store.run(plugin) } }
            } label: { Label("Plugins", systemImage: "puzzlepiece.extension") }
            .help("Run a plugin").disabled(store.busy != nil)
        }
    }
}

private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}
