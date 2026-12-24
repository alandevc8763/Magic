import GitCore
import SwiftUI

struct RepoView: View {
    @StateObject var store: RepoStore
    let openPath: @MainActor (String) -> Void
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Preferences.Key.ignoresSpace) private var ignoresSpace = false
    @AppStorage(Preferences.Key.pullMode) private var pullMode = Preferences.PullMode.fastForward

    var body: some View {
        NavigationSplitView {
            Sidebar(store: store).navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if let operation = store.operation { OperationBanner(store: store, operation: operation) }
                if !store.remoteNews.isEmpty { RemoteNewsBanner(store: store) }
                if let problem = store.fetchProblem { FetchProblemBanner(store: store, problem: problem) }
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
        .background(RepoWindowReader(store: store))
        .alert("Something Went Wrong", isPresented: present($store.error), presenting: store.error) { _ in
            Button("OK") {}
        } message: { Text($0) }
        .alert(store.confirmation?.title ?? "", isPresented: present($store.confirmation), presenting: store.confirmation) { item in
            Button(item.button, role: .destructive) { item.action() }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $store.prompt) { NameSheet(prompt: $0) }
        .sheet(item: $store.topologyPrompt) { AddTopologySheet(store: store, kind: $0.kind) }
        .sheet(item: $store.pushRequest) { PushSheet(store: store, request: $0) }
        .sheet(item: $store.resetRequest) { ResetSheet(store: store, request: $0) }
        .sheet(item: $store.remoteRequest) { RemoteSheet(store: store, request: $0) }
        .sheet(item: $store.rebasePlan) { RebaseView(store: store, plan: $0) }
        .sheet(item: $store.pluginOutput) { PluginOutputSheet(output: $0) }
        .sheet(isPresented: $store.isFindingFile) { FileFinder(store: store) }
        .sheet(isPresented: $store.isUndoing) { UndoSheet(store: store) }
        .onChange(of: ignoresSpace) { store.reloadDiffs() }
        .signInSheet(store.signIn)
        .onAppear { store.openRepository = openPath }
    }

    private var subtitle: String {
        var text = store.status.branch ?? store.status.head.map { L("Detached HEAD: \($0.short)") } ?? ""
        if store.status.ahead > 0 { text += "  ↑\(store.status.ahead)" }
        if store.status.behind > 0 { text += "  ↓\(store.status.behind)" }
        return text
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { openWindow(id: "projects") } label: { Label("Projects", systemImage: "rectangle.stack") }.help("Show all projects (⌘0)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            UpdateButton()
            if let busy = store.busy {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(busy).font(.callout).foregroundStyle(.secondary) }
                if store.canCancel {
                    Button { store.cancel() } label: { Label("Cancel", systemImage: "xmark.circle") }.help("Cancel: \(busy) (⌘.)")
                }
            }
            Button { store.fetch() } label: { Label("Fetch", systemImage: "arrow.triangle.2.circlepath") }
                .help("Fetch from all remotes").disabled(store.busy != nil || store.remotes.isEmpty)
            Menu {
                ForEach(Preferences.PullMode.allCases, id: \.self) { mode in
                    Button(mode.title) { store.pull(mode) }
                }
            } label: { Label("Pull", systemImage: "arrow.down.circle") } primaryAction: {
                store.pull(pullMode)
            }
            .help("Pull: \(pullMode.title)").disabled(store.busy != nil || store.status.upstream == nil)
            Button { store.push() } label: { Label("Push…", systemImage: "arrow.up.circle") }
                .help("Push the current branch to a remote of your choice (⇧⌘P)").disabled(store.busy != nil || store.remotes.isEmpty)
            Button { store.newBranch(at: nil) } label: { Label("Branch", systemImage: "arrow.triangle.branch") }
                .help("Create Branch").disabled(store.busy != nil)
            Button { store.newStash() } label: { Label("Stash", systemImage: "tray.and.arrow.down") }
                .help("Stash changes").disabled(store.busy != nil || store.status.changeCount == 0)
            Button { store.isUndoing = true } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .help("Undo a discard, reset, merge, rebase or commit (⌥⌘Z)").disabled(store.busy != nil)
            Button { store.isFindingFile = true } label: { Label("Find File", systemImage: "doc.text.magnifyingglass") }
                .help("Find a file to see its history or blame (⇧⌘O)")
            TerminalButton(folder: store.repo.root.path).help("Open this folder in the terminal (⌃⌘T)")
            PluginToolbarMenu(store: store)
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
