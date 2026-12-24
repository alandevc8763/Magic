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
                             commonDirectory: URL(fileURLWithPath: common, relativeTo: URL(fileURLWithPath: url.path, isDirectory: true)).standardizedFileURL)
    }

    private init(root: URL, gitDirectory: URL, commonDirectory: URL, git: GitRunner? = nil) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
        self.git = git ?? GitRunner(directory: root)
    }

    /// The same repository, whose commands get further variables, such as those of an `AskPassServer`.
    public func adding(_ environment: [String: String]) -> GitRepository {
        GitRepository(root: root, gitDirectory: gitDirectory, commonDirectory: commonDirectory, git: git.adding(environment))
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

    static let statusArguments = ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]

    public func status() async throws -> WorkingStatus {
        Parsers.status(try await git.run(Self.statusArguments, readOnly: true))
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

    /// - Parameter ignoringSpace: Hides changes of white space. No part of such a diff can be staged.
    public func diff(of file: FileChange, in id: ObjectID, ignoringSpace: Bool = false) async throws -> FileDiff {
        let options: [String] = Self.show + Self.patchOptions + (ignoringSpace ? ["--ignore-all-space"] : [])
        var diff = FileDiff(try await git.run(["--literal-pathspecs"] + options + [id.description, "--"] + file.allPaths, readOnly: true))
        diff.ignoresSpace = ignoringSpace
        if diff.isBinary, FileImages.isImage(file.path) {
            async let old = blob("\(id)^:" + (file.originalPath ?? file.path)), new = blob("\(id):" + file.path)
            diff.images = await FileImages(old: old, new: new)
        }
        return diff
    }

    public func diff(of file: FileChange, staged: Bool, ignoringSpace: Bool = false) async throws -> FileDiff {
        let space = ignoringSpace ? ["--ignore-all-space"] : []
        var diff: FileDiff
        if file.kind == .untracked {
            diff = FileDiff(try await git.run(["diff", "--no-index"] + Self.patchOptions + ["--", "/dev/null", file.path],
                                              readOnly: true, acceptedExitCodes: [0, 1]))
        } else {
            let options: [String] = (staged ? ["--cached"] : []) + Self.patchOptions + space
            diff = FileDiff(try await git.run(["--literal-pathspecs", "diff"] + options + ["--"] + file.allPaths, readOnly: true))
            diff.ignoresSpace = ignoringSpace
        }
        if diff.isBinary, FileImages.isImage(file.path) {
            let before = file.originalPath ?? file.path
            if staged {
                async let old = blob("HEAD:" + before), new = blob(":" + file.path)
                diff.images = await FileImages(old: old, new: new)
            } else {
                let url = root.appendingPathComponent(file.path)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                diff.images = FileImages(old: file.kind == .untracked ? nil : await blob(":" + before), new: size <= FileImages.sizeLimit ? try? Data(contentsOf: url) : nil)
            }
        }
        return diff
    }

    /// The contents of a file in a version, `nil` if it does not exist there or is too big to be shown.
    private func blob(_ name: String) async -> Data? {
        guard let size = Int((try? await git.text(["cat-file", "-s", name])) ?? ""), size <= FileImages.sizeLimit else { return nil }
        return try? await git.run(["cat-file", "blob", name], readOnly: true)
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
        let untracked = files.filter { $0.kind == .untracked }
        try await undoable(.discard, files.count == 1 ? files[0].path : "", isDestructive: true, movesHead: false,
                           paths: files.flatMap(\.allPaths), untracked: untracked.map(\.path)) {
            for file in untracked { try FileManager.default.trashItem(at: root.appendingPathComponent(file.path), resultingItemURL: nil) }
            try await withPaths(["restore", "--worktree"], files.filter { $0.kind != .untracked })
        }
    }

    /// Taking the side which has deleted the file deletes it.
    public func resolve(_ file: FileChange, useOurs: Bool) async throws {
        // "<mode> <object> <stage>\t<path>"; stage 2 is ours, 3 is theirs.
        let versions = Parsers.fields(try await git.run(["--literal-pathspecs", "ls-files", "--unmerged", "-z", "--", file.path], readOnly: true))
        guard versions.contains(where: { $0.split(separator: "\t")[0].hasSuffix(useOurs ? " 2" : " 3") }) else {
            try await git.run(["--literal-pathspecs", "rm", "--quiet", "--force", "--", file.path])
            return
        }
        try await git.run(["--literal-pathspecs", "checkout", useOurs ? "--ours" : "--theirs", "--", file.path])
        try await stage([file])
    }

    public func commit(message: String, amend: Bool) async throws {
        func run() async throws { try await git.run(["commit", "--file=-"] + (amend ? ["--amend"] : []), input: Data(message.utf8)) }
        // Without its merge, a commit finishing one could not be undone properly. The merge as a whole can.
        guard ongoingOperation() == nil else { return try await run() }
        try await undoable(amend ? .amend : .commit, String(message.prefix { $0 != "\n" }), hasFiles: false, run)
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
    public func deleteBranch(_ name: String) async throws {
        let upstream = try? await git.text(["rev-parse", "--abbrev-ref", name + "@{upstream}"])
        try await undoable(.deleteBranch, name, deleting: "refs/heads/" + name, object: try await git.text(["rev-parse", "refs/heads/" + name]), upstream: upstream) {
            try await git.run(["branch", "--delete", "--", name])
        }
    }
    public func createTag(_ name: String, at id: ObjectID) async throws { try await git.run(["tag", "--", name, id.description]) }
    public func merge(_ name: String) async throws { try await undoable(.merge, name) { try await git.run(["merge", "--no-edit", name]) } }
    public func rebase(onto name: String) async throws { try await undoable(.rebase, name) { try await git.run(["rebase", name]) } }
    public func cherryPick(_ id: ObjectID) async throws { try await undoable(.cherryPick, id.short) { try await git.run(["cherry-pick", id.description]) } }
    public func revert(_ id: ObjectID) async throws { try await undoable(.revert, id.short) { try await git.run(["revert", "--no-edit", id.description]) } }
    public func abort(_ operation: OngoingOperation) async throws { try await git.run([operation.rawValue, "--abort"]) }
    public func resume(_ operation: OngoingOperation) async throws { try await git.run([operation.rawValue, "--continue"]) }

    // MARK: Stash

    public func stashPush(message: String) async throws {
        try await git.run(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["--message", message]))
    }
    public func stashApply(_ stash: Stash) async throws { try await git.run(["stash", "apply", stash.selector]) }
    public func stashPop(_ stash: Stash) async throws { try await git.run(["stash", "pop", stash.selector]) }
    public func stashDrop(_ stash: Stash) async throws {
        try await undoable(.dropStash, stash.message, deleting: "stash", object: stash.target.description) { try await git.run(["stash", "drop", stash.selector]) }
    }

    // MARK: Remotes

    public enum PullMode: Sendable { case fastForward, merge, rebase }
    public func pull(_ mode: PullMode) async throws {
        let branch = try await git.text(["symbolic-ref", "--quiet", "--short", "HEAD"], acceptedExitCodes: [0, 1])
        let remote = try await git.text(["config", "--get", "branch.\(branch).remote"], acceptedExitCodes: [0, 1])
        guard try await remotes().contains(remote) else {
            // Nothing to download, or not set up: git explains what is missing.
            let option = mode == .fastForward ? "--ff-only" : mode == .merge ? "--no-rebase" : "--rebase"
            try await git.run(["pull", "--no-edit", option])
            return
        }
        try await fetch(remote)
        try Task.checkCancellation()
        // Only the download can be cancelled. Terminating git here would leave the working tree half updated.
        try await Task {
            try await undoable(.pull, branch) {
                switch mode {
                case .fastForward: try await git.run(["merge", "--ff-only", "@{upstream}"])
                case .merge: try await git.run(["merge", "--no-edit", "@{upstream}"])
                case .rebase: try await git.run(["rebase"])
                }
            }
        }.value
    }
}
