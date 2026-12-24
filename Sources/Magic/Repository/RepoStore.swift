import AppKit
import GitCore

enum Page: Hashable { case changes, history, file(FileTarget) }

struct Confirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let button: String
    let action: @MainActor () -> Void
}

struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let button: String
    var allowsEmpty = false
    let action: @MainActor (String) -> Void
}

/// State of one repository window.
@MainActor
final class RepoStore: ObservableObject {
    /// Commands modifying a repository which are running in any window.
    private(set) static var runningCommands = 0
    let repo: GitRepository
    @Published var section: Page = .history
    @Published private(set) var status = WorkingStatus()
    @Published private(set) var operation: OngoingOperation?
    @Published private(set) var refs: [GitRef] = []
    @Published private(set) var refsByCommit: [ObjectID: [GitRef]] = [:]
    @Published private(set) var stashes: [Stash] = []
    @Published private(set) var remotes: [String] = []
    @Published private(set) var submodules: [Submodule] = []
    @Published private(set) var worktrees: [Worktree] = []
    /// New commits and branches brought by fetching, which have not been pulled or closed yet.
    @Published var remoteNews: [RemoteBranchChange] = []

    @Published var fetchProblem: FetchProblem?
    /// The last fetch which has reached all remotes, since the window was opened.
    @Published private(set) var lastFetch: Date?
    let signIn = SignIn()

    @Published private(set) var rows: [HistoryRow] = []
    /// Lets the table notice a change without comparing the rows.
    @Published private(set) var rowsVersion = 0
    @Published private(set) var isLoadingHistory = false
    @Published var allBranches = true { didSet { if allBranches != oldValue { reloadHistory() } } }
    @Published var search = "" { didSet { if search != oldValue { applySearch() } } }
    /// Rows matching the search, `nil` while not searching.
    @Published private(set) var matches: [HistoryRow]?
    @Published var selectedCommit: ObjectID? { didSet { if selectedCommit != oldValue { loadDetails() } } }
    @Published private(set) var details: CommitDetails?
    @Published var selectedCommitFile: String? { didSet { if selectedCommitFile != oldValue { loadCommitDiff() } } }
    @Published private(set) var commitDiff: FileDiff?

    @Published var unstagedSelection: Set<String> = [] {
        didSet {
            guard unstagedSelection != oldValue else { return }
            if !unstagedSelection.isEmpty { stagedSelection = [] }
            loadWorkingDiff()
        }
    }
    @Published var stagedSelection: Set<String> = [] {
        didSet {
            guard stagedSelection != oldValue else { return }
            if !stagedSelection.isEmpty { unstagedSelection = [] }
            loadWorkingDiff()
        }
    }
    @Published private(set) var workingDiff: FileDiff?
    @Published var message: String { didSet { UserDefaults.standard.set(message, forKey: draftKey) } }
    @Published var amend = false { didSet { if amend != oldValue { amendChanged() } } }

    @Published private(set) var busy: String?
    /// The running command can be cancelled without leaving anything half done.
    @Published private(set) var canCancel = false
    private var command: Task<Void, Never>?
    @Published var error: String?
    @Published var confirmation: Confirmation?
    @Published var prompt: NamePrompt?
    @Published var topologyPrompt: TwoFieldPrompt?
    @Published var pushRequest: PushRequest?
    @Published var resetRequest: ResetRequest?
    @Published var remoteRequest: RemoteRequest?
    @Published var rebasePlan: RebasePlan?
    @Published var pluginOutput: PluginOutput?
    @Published var isFindingFile = false
    @Published var isUndoing = false
    /// Opens another repository, set by the window.
    var openRepository: (@MainActor (String) -> Void)?
    /// Where to return to from a file.
    private var previousSections: [Page] = []

    private var watcher: FileWatcher?
    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false
    private var historyTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var detailsTask: Task<Void, Never>?
    private var commitDiffTask: Task<Void, Never>?
    private var workingDiffTask: Task<Void, Never>?
    private var historySignature: Int?
    private(set) var historyLimit = Preferences.historyLimit
    private var fetchTask: Task<Void, Never>?
    private var backgroundFetch: Task<Void, Never>?
    private var failedFetches = 0
    private var topologyTask: Task<Void, Never>?
    private var amendedMessage: String?
    private var draftKey: String { "draft:" + repo.root.path }

    init(repo: GitRepository) {
        self.repo = repo
        message = UserDefaults.standard.string(forKey: "draft:" + repo.root.path) ?? ""
        watcher = FileWatcher(directories: [repo.root, repo.gitDirectory, repo.commonDirectory]) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        signIn.onRefuse = { [weak self] in self?.cancel() }
        // Not after the first refresh: git status can take seconds in a big working tree.
        reloadHistory()
        refresh()
        loadTopology()
        fetchTask = Task { [weak self] in
            // The first time soon after opening, but not together with everything else.
            var last = Date.distantPast
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            while !Task.isCancelled {
                let interval = Double(Preferences.fetchMinutes) * 60
                if interval > 0, Date().timeIntervalSince(last) >= interval, let self, self.busy == nil, !self.remotes.isEmpty {
                    last = Date()
                    self.fetchInBackground()
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    deinit { fetchTask?.cancel() }

    private func loadTopology() {
        topologyTask?.cancel()
        topologyTask = Task {
            async let newSubmodules = repo.submodules()
            async let newWorktrees = repo.worktrees()
            let (submodules, worktrees) = await ((try? newSubmodules) ?? [], (try? newWorktrees) ?? [])
            guard !Task.isCancelled else { return }
            if submodules != self.submodules { self.submodules = submodules }
            if worktrees != self.worktrees { self.worktrees = worktrees }
        }
    }

    // MARK: Refresh

    /// Requests arriving during a refresh are merged into one more run, so a busy build cannot pile up git processes.
    func refresh() {
        guard refreshTask == nil else { refreshAgain = true; return }
        refreshTask = Task {
            await loadState()
            try? await Task.sleep(nanoseconds: 300_000_000)
            refreshTask = nil
            if refreshAgain { refreshAgain = false; refresh() }
        }
    }

    private func loadState() async {
        do {
            async let newStatus = repo.status()
            async let newRefs = repo.refs()
            async let newStashes = repo.stashes()
            async let newRemotes = repo.remotes()
            let (status, refs, stashes, remotes) = try await (newStatus, newRefs, newStashes, newRemotes)
            // Assigning a published value redraws the window, even if it is equal.
            if status != self.status { self.status = status }
            if stashes != self.stashes { self.stashes = stashes }
            if remotes != self.remotes { self.remotes = remotes }
            let operation = repo.ongoingOperation()
            if operation != self.operation { self.operation = operation }
            if refs != self.refs {
                self.refs = refs
                refsByCommit = Dictionary(grouping: refs, by: \.target)
            }
            pruneSelection()
            pruneNews()
            loadWorkingDiff()

            var hasher = Hasher()
            hasher.combine(status.head)
            hasher.combine(refs.map(\.target))
            let signature = hasher.finalize()
            if signature != historySignature {
                let isFirst = historySignature == nil
                historySignature = signature
                if !isFirst { reloadHistory(); loadTopology() }
            }
            if selectedCommit == nil { selectedCommit = status.head }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func reloadHistory() {
        historyTask?.cancel()
        isLoadingHistory = true
        historyLimit = Preferences.historyLimit
        let stream = repo.history(allBranches: allBranches, limit: historyLimit)
        // The first load is shown as it arrives. A reload replaces the rows at once, to keep the scroll position.
        let incremental = rows.isEmpty
        historyTask = Task {
            do {
                var loaded: [HistoryRow] = []
                for try await batch in stream {
                    if incremental { rows += batch; rowsVersion += 1 } else { loaded += batch }
                }
                guard !Task.isCancelled else { return }
                if !incremental { rows = loaded; rowsVersion += 1 }
                applySearch()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            isLoadingHistory = false
        }
    }

    private func applySearch() {
        searchTask?.cancel()
        let term = search.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else {
            if matches != nil { matches = nil; rowsVersion += 1 }
            return
        }
        let rows = rows
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let found = await Task.detached {
                let id = term.lowercased()
                let isID = id.count >= 4 && id.allSatisfy(\.isHexDigit)
                return rows.filter {
                    $0.commit.subject.range(of: term, options: .caseInsensitive) != nil
                        || $0.commit.author.range(of: term, options: .caseInsensitive) != nil
                        || (isID && $0.commit.id.description.hasPrefix(id))
                }
            }.value
            guard !Task.isCancelled else { return }
            matches = found
            rowsVersion += 1
        }
    }

    // MARK: Details

    private func loadDetails() {
        detailsTask?.cancel()
        guard let id = selectedCommit else { details = nil; selectedCommitFile = nil; return }
        detailsTask = Task {
            // Holding an arrow key shall not start git for every commit passed.
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            do {
                let details = try await repo.details(of: id)
                guard !Task.isCancelled else { return }
                self.details = details
                selectedCommitFile = nil
                commitDiff = nil
                selectedCommitFile = details.files.first?.path
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func loadCommitDiff() {
        commitDiffTask?.cancel()
        guard let details, let file = details.files.first(where: { $0.path == selectedCommitFile }) else {
            commitDiff = nil
            return
        }
        commitDiffTask = Task {
            do {
                let diff = try await repo.diff(of: file, in: details.id, ignoringSpace: Preferences.ignoresSpace)
                if !Task.isCancelled { commitDiff = diff }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    // MARK: Working tree

    var unstagedFiles: [FileChange] { status.conflicts + status.unstaged }

    /// The file whose diff is shown, only if exactly one is selected.
    var currentFile: (file: FileChange, staged: Bool)? {
        if unstagedSelection.count == 1, let file = unstagedFiles.first(where: { unstagedSelection.contains($0.path) }) {
            return (file, false)
        }
        if stagedSelection.count == 1, let file = status.staged.first(where: { stagedSelection.contains($0.path) }) {
            return (file, true)
        }
        return nil
    }

    private func pruneSelection() {
        let unstaged = unstagedSelection.intersection(unstagedFiles.map(\.path))
        if unstaged != unstagedSelection { unstagedSelection = unstaged }
        let staged = stagedSelection.intersection(status.staged.map(\.path))
        if staged != stagedSelection { stagedSelection = staged }
    }

    private func loadWorkingDiff() {
        workingDiffTask?.cancel()
        guard let (file, staged) = currentFile else {
            if workingDiff != nil { workingDiff = nil }
            return
        }
        workingDiffTask = Task {
            do {
                let diff = try await repo.diff(of: file, staged: staged, ignoringSpace: Preferences.ignoresSpace)
                if !Task.isCancelled, diff != workingDiff { workingDiff = diff }
            } catch {
                // The file can be gone already, the refresh triggered by its removal is going to deselect it.
                if !Task.isCancelled { workingDiff = nil }
            }
        }
    }

    /// After the way diffs are made has changed.
    func reloadDiffs() {
        loadCommitDiff()
        loadWorkingDiff()
    }

    func undo(_ point: RestorePoint) {
        perform(L("Undo")) { repo in
            let message = try await repo.undo(point)
            await MainActor.run { if let message, self.message.isEmpty { self.message = message } }
        }
    }

    func stage(_ files: [FileChange]) { perform(L("Stage")) { try await $0.stage(files) } }
    func unstage(_ files: [FileChange]) { perform(L("Unstage")) { try await $0.unstage(files) } }

    func applyLines(_ lines: Set<LineRef>) {
        guard let (_, staged) = currentFile, let patch = workingDiff?.patch(selecting: lines, reverse: staged) else { return }
        perform(staged ? L("Unstage") : L("Stage")) { try await $0.applyToIndex(patch, reverse: staged) }
    }

    /// Takes back a part of the unstaged changes of the current file.
    func discardLines(_ lines: Set<LineRef>) {
        guard let (file, staged) = currentFile, !staged, let diff = workingDiff, let patch = diff.patch(selecting: lines, reverse: true) else { return }
        // All of a new file is the file itself, which can go to the Trash.
        if file.kind == .untracked, lines.isSuperset(of: diff.changedLines) { discard([file]); return }
        let count = lines.intersection(diff.changedLines).count
        confirmation = Confirmation(title: L("Discard these lines?"), message: file.path + "\n" + L("Changed lines: \(count)") + "\n" + L("You can bring this back with Undo for 30 days."), button: L("Discard")) { [self] in
            perform(L("Discard Changes")) { try await $0.discard(patch, in: file) }
        }
    }

    func ignore(_ rules: [String], scope: IgnoreScope) { perform(L("Ignore")) { try $0.ignore(rules, scope: scope) } }

    func discard(_ files: [FileChange]) {
        let untracked = files.filter { $0.kind == .untracked }.count
        var text = files.count == 1 ? files[0].path : L("\(files.count) files")
        if untracked < files.count { text += "\n" + L("Unstaged changes of tracked files are taken away.") }
        if untracked > 0 { text += "\n" + L("Untracked files are moved to the Trash.") }
        text += "\n" + L("You can bring this back with Undo for 30 days.")
        confirmation = Confirmation(title: L("Discard changes?"), message: text, button: L("Discard")) { [self] in
            perform(L("Discard Changes")) { try await $0.discard(files) }
        }
    }

    var canCommit: Bool {
        busy == nil && status.conflicts.isEmpty && operation != .rebase
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!status.staged.isEmpty || amend || operation == .merge)
    }

    func commit() {
        guard canCommit else { return }
        let message = message, amend = amend
        perform(L("Commit"), { try await $0.commit(message: message, amend: amend) }) { [self] in
            amendedMessage = nil
            self.amend = false
            self.message = ""
        }
    }

    private func amendChanged() {
        if amend, message.isEmpty {
            Task {
                guard let text = try? await repo.headMessage(), amend, message.isEmpty else { return }
                amendedMessage = text
                message = text
            }
        } else if !amend, message == amendedMessage {
            message = ""
        }
    }

    // MARK: Commands

    /// Runs one modifying command at a time; the message of git is shown if it fails.
    /// - Parameter usesRemote: Stops a fetch in the background, as both would lock the same remote branches, and can be cancelled.
    /// - Parameter cancellable: Defaults to `usesRemote`.
    func perform(_ title: String, usesRemote: Bool = false, cancellable: Bool? = nil, _ action: @escaping @Sendable (GitRepository) async throws -> Void,
                 then: (@MainActor () -> Void)? = nil) {
        guard busy == nil else { return }
        busy = title
        canCancel = cancellable ?? usesRemote
        Self.runningCommands += 1
        command = Task {
            if usesRemote {
                backgroundFetch?.cancel()
                await backgroundFetch?.value
            }
            do {
                try Task.checkCancellation()
                try await action(repo.adding(signIn.environment()))
                then?()
            } catch {
                // Git can also fail because of being cancelled.
                if !Task.isCancelled { self.error = L("\(title) failed") + "\n\n" + error.localizedDescription }
            }
            signIn.finish()
            busy = nil
            canCancel = false
            command = nil
            Self.runningCommands -= 1
            refresh()
            loadTopology()
        }
    }

    func cancel() {
        guard canCancel else { return }
        // Once is enough, and the button disappears.
        canCancel = false
        command?.cancel()
    }

    func fetch() {
        perform(L("Fetch"), usesRemote: true) { repo in
            let result = try await repo.fetch()
            await MainActor.run { self.finishFetch(result, inBackground: false) }
            if let failure = result.failure { throw failure }
        }
    }

    private func finishFetch(_ result: FetchResult, inBackground: Bool) {
        report(result.changes)
        guard let failure = result.failure else {
            failedFetches = 0
            lastFetch = Date()
            if fetchProblem != nil { fetchProblem = nil }
            return
        }
        guard inBackground, !(failure is CancellationError) else { return }
        failedFetches += 1
        let needsSignIn = (failure as? GitError)?.needsSignIn ?? false
        // Being offline for a moment is not worth a message, a second failure is. Told once, until a fetch succeeds.
        if failedFetches == (needsSignIn ? 1 : 2) { fetchProblem = FetchProblem(message: failure.localizedDescription, needsSignIn: needsSignIn) }
    }

    func pull(_ mode: Preferences.PullMode) {
        perform(L("Pull"), usesRemote: true) { [mode = mode.core] in try await $0.pull(mode) }
    }

    func fetchInBackground() {
        guard backgroundFetch == nil else { return }
        backgroundFetch = Task {
            do { finishFetch(try await repo.fetch(asking: false), inBackground: true) }
            catch { finishFetch(FetchResult(failure: error), inBackground: true) }
            backgroundFetch = nil
            refresh()
        }
    }

    private func report(_ changes: [RemoteBranchChange]) {
        guard !changes.isEmpty else { return }
        var news = remoteNews
        for var change in changes {
            if let index = news.firstIndex(where: { $0.name == change.name }) {
                change.newCommits += news[index].newCommits
                change.isNewBranch = change.isNewBranch || news[index].isNewBranch
                news[index] = change
            } else { news.append(change) }
        }
        remoteNews = news
    }

    /// Removes what has been pulled meanwhile, or is gone from the remote.
    private func pruneNews() {
        let names = Set(refs.filter { $0.kind == .remote }.map(\.name))
        let news = remoteNews.filter { names.contains($0.name) && !($0.name == status.upstream && status.behind == 0) }
        if news != remoteNews { remoteNews = news }
    }

    /// Asks where to push the current branch to.
    func push() {
        guard busy == nil, pushRequest == nil else { return }
        guard let branch = status.branch else { error = L("There is no current branch to push."); return }
        let upstream = status.upstream, remotes = remotes
        Task {
            do {
                guard let target = try await repo.defaultPushTarget(of: branch, upstream: upstream, remotes: remotes) else {
                    error = L("This repository has no remote.")
                    return
                }
                pushRequest = PushRequest(branch: branch, target: target)
            } catch { self.error = error.localizedDescription }
        }
    }

    func newBranch(at id: ObjectID?) {
        prompt = NamePrompt(title: id.map { L("Create Branch at \($0.short)") } ?? L("Create Branch"), button: L("Create and Switch")) { [self] name in
            perform(L("Create Branch")) { try await $0.createBranch(name, at: id) }
        }
    }

    func newTag(at id: ObjectID) {
        prompt = NamePrompt(title: L("Create Tag at \(id.short)"), button: L("Create")) { [self] name in
            perform(L("Create Tag")) { try await $0.createTag(name, at: id) }
        }
    }

    func newStash() {
        prompt = NamePrompt(title: L("Stash all changes (message is optional)"), button: L("Stash"), allowsEmpty: true) { [self] name in
            perform("Stash") { try await $0.stashPush(message: name) }
        }
    }

    func confirm(_ title: String, _ message: String, button: String, usesRemote: Bool = false, _ action: @escaping @Sendable (GitRepository) async throws -> Void) {
        confirmation = Confirmation(title: title, message: message, button: button) { [self] in perform(button, usesRemote: usesRemote, action) }
    }

    func openFile(_ target: FileTarget) {
        previousSections.append(section)
        section = .file(target)
    }

    /// Changes the view of a file without adding a step for going back.
    func replaceFile(_ target: FileTarget) { section = .file(target) }

    func goBack() { section = previousSections.popLast() ?? .history }

    func startRebase(from id: ObjectID) {
        Task {
            do { rebasePlan = RebasePlan(first: id, steps: try await repo.rebaseSteps(from: id)) }
            catch { self.error = error.localizedDescription }
        }
    }

    func run(_ plugin: Plugin, commit: ObjectID? = nil, files: [String] = []) {
        let input = Plugin.Input(branch: status.branch, commit: commit, files: files)
        let start = { @MainActor [self] in
            perform(plugin.manifest.name, cancellable: true) { repo in
                let text = try await plugin.run(in: repo.root, input: input)
                await MainActor.run { self.pluginOutput = PluginOutput(title: plugin.manifest.name, text: text) }
            }
        }
        guard plugin.manifest.confirm == true else { start(); return }
        confirmation = Confirmation(title: L("Run the plugin “\(plugin.manifest.name)”?"), message: plugin.manifest.description ?? "", button: L("Run"), action: start)
    }

    func show(_ ref: ObjectID) {
        search = ""
        section = .history
        selectedCommit = ref
    }
}
