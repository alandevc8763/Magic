import Foundation

/// Everything the app can do with one repository. Stateless, so that all members are safe to call concurrently.
public struct GitRepository: Sendable {
    public let root: URL
    public let gitDirectory: URL
    /// Differs from `gitDirectory` in a linked worktree; contains the refs.
    public let commonDirectory: URL
    let git: GitRunner

    public static func open(_ url: URL) async throws -> GitRepository {
        let git = GitRunner(directory: url)
        let root = URL(fileURLWithPath: try await git.text(["rev-parse", "--show-toplevel"]))
        let gitDir = try await git.text(["rev-parse", "--absolute-git-dir"])
        let common = try await git.text(["rev-parse", "--git-common-dir"])
        return GitRepository(root: root, gitDirectory: URL(fileURLWithPath: gitDir),
                             commonDirectory: URL(fileURLWithPath: common, relativeTo: url).standardizedFileURL)
    }

    private init(root: URL, gitDirectory: URL, commonDirectory: URL) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
        git = GitRunner(directory: root)
    }

    // MARK: Reading

    /// Streams the history with its finished graph. The first batch is small, to show something immediately.
    public func history(allBranches: Bool, limit: Int) -> AsyncThrowingStream<[HistoryRow], Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let head = try? await git.text(["rev-parse", "--quiet", "--verify", "HEAD"])
                    var arguments = ["log", "-z", "--no-color", "--no-show-signature",
                                     "--pretty=format:" + LogParser.format, "--max-count=\(limit)"]
                    if allBranches { arguments += ["--branches", "--remotes", "--tags"] }
                    if head != nil { arguments.append("HEAD") }
                    // Without any revision git would fail on a repository which has no commits yet.
                    if head == nil {
                        let any = try await git.text(["for-each-ref", "--count=1"])
                        if any.isEmpty || !allBranches { continuation.finish(); return }
                    }
                    arguments.append("--")

                    var parser = LogParser(), graph = GraphBuilder(), batch: [HistoryRow] = [], batchSize = 200
                    func emit(_ commits: [Commit]) {
                        for commit in commits {
                            batch.append(HistoryRow(commit: commit, graph: graph.add(id: commit.id, parents: commit.parents)))
                            if batch.count >= batchSize {
                                continuation.yield(batch)
                                batch = []
                                batchSize = 10_000
                            }
                        }
                    }
                    for try await chunk in git.stream(arguments) {
                        try Task.checkCancellation()
                        emit(parser.append(chunk))
                    }
                    emit(parser.finish())
                    if !batch.isEmpty { continuation.yield(batch) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func refs() async throws -> [GitRef] {
        let format = ["%(objectname)", "%(*objectname)", "%(refname)", "%(upstream:short)", "%(HEAD)", "%(symref)"]
            .joined(separator: "%00")
        return Parsers.refs(try await git.run(
            ["for-each-ref", "--format=" + format, "refs/heads", "refs/remotes", "refs/tags"], readOnly: true))
    }

    public func stashes() async throws -> [Stash] {
        let parts = Parsers.fields(try await git.run(["stash", "list", "-z", "--format=%gd%x00%H%x00%gs"], readOnly: true))
        return stride(from: 0, to: parts.count - 2, by: 3).compactMap { i in
            ObjectID(parts[i + 1]).map { Stash(selector: parts[i], target: $0, message: parts[i + 2]) }
        }
    }

    public func remotes() async throws -> [String] {
        try await git.text(["remote"]).split(separator: "\n").map(String.init)
    }

    public func status() async throws -> WorkingStatus {
        Parsers.status(try await git.run(
            ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], readOnly: true))
    }

    public func ongoingOperation() -> OngoingOperation? {
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: gitDirectory.appendingPathComponent(name).path)
        }
        if exists("rebase-merge") || exists("rebase-apply") { return .rebase }
        if exists("MERGE_HEAD") { return .merge }
        if exists("CHERRY_PICK_HEAD") { return .cherryPick }
        if exists("REVERT_HEAD") { return .revert }
        return nil
    }

    public func details(of id: ObjectID) async throws -> CommitDetails {
        async let message = git.text(["log", "-1", "--no-show-signature", "--format=%aN <%aE>%n%B", id.description])
        async let files = git.run(Self.show + ["--name-status", "-z", id.description, "--"], readOnly: true)
        let lines = try await message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return CommitDetails(id: id, message: lines.count > 1 ? String(lines[1]) : "", author: String(lines[0]),
                             files: Parsers.nameStatus(try await files))
    }

    /// A merge is compared to its first parent, i.e. shows what it brought into the branch.
    private static let show = ["show", "--format=", "--no-show-signature", "--no-color", "--no-ext-diff", "-M", "-m", "--first-parent"]
    /// The prefixes are configurable, but a patch built from the diff needs the default ones.
    private static let patchOptions = ["--patch", "--no-color", "--no-ext-diff", "--no-textconv",
                                       "--src-prefix=a/", "--dst-prefix=b/", "-U3", "-M"]

    public func diff(of file: FileChange, in id: ObjectID) async throws -> FileDiff {
        FileDiff(try await git.run(["--literal-pathspecs"] + Self.show + Self.patchOptions + [id.description, "--"] + file.allPaths,
                                   readOnly: true))
    }

    public func diff(of file: FileChange, staged: Bool) async throws -> FileDiff {
        if file.kind == .untracked {
            return FileDiff(try await git.run(["diff", "--no-index"] + Self.patchOptions + ["--", "/dev/null", file.path],
                                              readOnly: true, acceptedExitCodes: [0, 1]))
        }
        return FileDiff(try await git.run(["--literal-pathspecs", "diff"] + (staged ? ["--cached"] : []) + Self.patchOptions
                                          + ["--"] + file.allPaths, readOnly: true))
    }

    public func headMessage() async throws -> String {
        try await git.text(["log", "-1", "--no-show-signature", "--format=%B"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Index and working tree

    private func withPaths(_ arguments: [String], _ files: [FileChange]) async throws {
        guard !files.isEmpty else { return }
        // Passed on standard input, as thousands of paths exceed the length limit of a command line.
        let input = Data(files.flatMap(\.allPaths).joined(separator: "\0").utf8)
        try await git.run(["--literal-pathspecs"] + arguments + ["--pathspec-from-file=-", "--pathspec-file-nul"], input: input)
    }

    public func stage(_ files: [FileChange]) async throws { try await withPaths(["add", "--all"], files) }
    public func unstage(_ files: [FileChange]) async throws { try await withPaths(["reset", "--quiet"], files) }

    public func applyToIndex(_ patch: Data, reverse: Bool) async throws {
        try await git.run(["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["--reverse"] : []) + ["-"], input: patch)
    }

    /// Tracked files are restored from the index. Untracked files exist nowhere else, so they go to the Trash.
    public func discard(_ files: [FileChange]) async throws {
        for file in files where file.kind == .untracked {
            try FileManager.default.trashItem(at: root.appendingPathComponent(file.path), resultingItemURL: nil)
        }
        try await withPaths(["restore", "--worktree"], files.filter { $0.kind != .untracked })
    }

    public func resolve(_ file: FileChange, useOurs: Bool) async throws {
        try await git.run(["--literal-pathspecs", "checkout", useOurs ? "--ours" : "--theirs", "--", file.path])
        try await stage([file])
    }

    public func commit(message: String, amend: Bool) async throws {
        try await git.run(["commit", "--file=-"] + (amend ? ["--amend"] : []), input: Data(message.utf8))
    }

    // MARK: Branches and history

    public func switchTo(branch: String) async throws { try await git.run(["switch", branch]) }
    public func switchToNewBranch(tracking remoteBranch: String) async throws { try await git.run(["switch", "--track", remoteBranch]) }
    public func detach(at id: ObjectID) async throws { try await git.run(["switch", "--detach", id.description]) }
    public func createBranch(_ name: String, at id: ObjectID?) async throws {
        try await git.run(["check-ref-format", "--branch", name], readOnly: true)
        try await git.run(["switch", "--create", name] + (id.map { [$0.description] } ?? []))
    }
    /// Refused by git unless the branch is merged.
    public func deleteBranch(_ name: String) async throws { try await git.run(["branch", "--delete", "--", name]) }
    public func createTag(_ name: String, at id: ObjectID) async throws { try await git.run(["tag", "--", name, id.description]) }
    public func merge(_ name: String) async throws { try await git.run(["merge", "--no-edit", name]) }
    public func rebase(onto name: String) async throws { try await git.run(["rebase", name]) }
    public func cherryPick(_ id: ObjectID) async throws { try await git.run(["cherry-pick", id.description]) }
    public func revert(_ id: ObjectID) async throws { try await git.run(["revert", "--no-edit", id.description]) }
    public func abort(_ operation: OngoingOperation) async throws { try await git.run([operation.rawValue, "--abort"]) }
    public func resume(_ operation: OngoingOperation) async throws { try await git.run([operation.rawValue, "--continue"]) }

    // MARK: Stash

    public func stashPush(message: String) async throws {
        try await git.run(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["--message", message]))
    }
    public func stashApply(_ stash: Stash) async throws { try await git.run(["stash", "apply", stash.selector]) }
    public func stashPop(_ stash: Stash) async throws { try await git.run(["stash", "pop", stash.selector]) }
    public func stashDrop(_ stash: Stash) async throws { try await git.run(["stash", "drop", stash.selector]) }

    // MARK: Remotes

    public enum PullMode: Sendable { case fastForward, merge, rebase }
    public func fetch() async throws { try await git.run(["fetch", "--all"]) }
    public func pull(_ mode: PullMode) async throws {
        let option: String
        switch mode {
        case .fastForward: option = "--ff-only"
        case .merge: option = "--no-rebase"
        case .rebase: option = "--rebase"
        }
        try await git.run(["pull", "--no-edit", option])
    }
    public func push() async throws { try await git.run(["push"]) }
    public func publish(branch: String, to remote: String) async throws {
        try await git.run(["push", "--set-upstream", remote, branch])
    }
}
