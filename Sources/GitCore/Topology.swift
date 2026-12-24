import Foundation

public struct Submodule: Sendable, Hashable, Identifiable {
    public enum State: Sendable { case current, notInitialized, differentCommit, conflicted }
    public let path: String
    public let commit: ObjectID
    public let state: State
    public var id: String { path }
}

public struct Worktree: Sendable, Hashable, Identifiable {
    public let path: String
    public let head: ObjectID?
    /// `nil` if HEAD is detached.
    public let branch: String?
    public let isMain: Bool
    public let isLocked: Bool
    /// The directory does not exist any more.
    public let isMissing: Bool
    public var id: String { path }
}

extension GitRepository {
    // MARK: Submodules

    public func submodules() async throws -> [Submodule] {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitmodules").path) else { return [] }
        let output = try await git.text(["submodule", "status"])
        return output.split(separator: "\n").compactMap { line in
            guard let marker = line.first else { return nil }
            let parts = line.dropFirst().split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let commit = ObjectID(String(parts[0])) else { return nil }
            let state: Submodule.State
            switch marker {
            case "-": state = .notInitialized
            case "+": state = .differentCommit
            case "U": state = .conflicted
            default: state = .current
            }
            var path = String(parts[1])
            // The description of the commit is only appended to an initialized submodule.
            if state != .notInitialized, path.hasSuffix(")"), let range = path.range(of: " (", options: .backwards) {
                path = String(path[..<range.lowerBound])
            }
            return Submodule(path: path, commit: commit, state: state)
        }
    }

    /// - Parameter submodule: `nil` updates all.
    public func updateSubmodule(_ submodule: Submodule?) async throws {
        try await remoteGit().run(["submodule", "update", "--init", "--recursive"] + (submodule.map { ["--", $0.path] } ?? []))
    }
    public func syncSubmodules() async throws { try await git.run(["submodule", "sync", "--recursive"]) }
    public func addSubmodule(url: String, path: String) async throws {
        try await remoteGit().run(["submodule", "add", "--", url] + (path.isEmpty ? [] : [path]))
    }
    /// Refused by git if the submodule has local changes.
    public func removeSubmodule(_ submodule: Submodule) async throws {
        try await git.run(["submodule", "deinit", "--", submodule.path])
        try await git.run(["--literal-pathspecs", "rm", "--quiet", "--", submodule.path])
    }

    // MARK: Worktrees

    public func worktrees() async throws -> [Worktree] {
        let fields = Parsers.fields(try await git.run(["worktree", "list", "--porcelain", "-z"], readOnly: true))
        var result: [Worktree] = []
        for block in fields.split(separator: "") {
            var values: [String: String] = [:]
            for field in block {
                let parts = field.split(separator: " ", maxSplits: 1).map(String.init)
                values[parts[0]] = parts.count == 2 ? parts[1] : ""
            }
            guard let path = values["worktree"] else { continue }
            result.append(Worktree(path: path, head: values["HEAD"].flatMap { ObjectID($0) },
                                   branch: values["branch"].map { $0.replacingOccurrences(of: "refs/heads/", with: "", options: .anchored) },
                                   isMain: result.isEmpty, isLocked: values["locked"] != nil, isMissing: values["prunable"] != nil))
        }
        return result
    }

    /// - Parameter createsBranch: `branch` is created at HEAD, instead of being checked out.
    public func addWorktree(at path: String, branch: String, createsBranch: Bool) async throws {
        try await git.run(["check-ref-format", "--branch", branch], readOnly: true)
        try await git.run(["worktree", "add"] + (createsBranch ? ["-b", branch, "--", path] : ["--", path, branch]))
    }
    /// Refused by git if the worktree has changes.
    public func removeWorktree(_ worktree: Worktree) async throws { try await git.run(["worktree", "remove", "--", worktree.path]) }
    public func pruneWorktrees() async throws { try await git.run(["worktree", "prune"]) }
}

public struct CloneOptions: Sendable {
    public var url = ""
    public var destination = ""
    public var branch = ""
    /// Only the latest commits are fetched; 0 fetches all.
    public var depth = 0
    public var includesSubmodules = true
    public init() {}

    /// The directory name git would choose.
    public static func directoryName(for url: String) -> String {
        var name = url.trimmingCharacters(in: .whitespaces)
        while name.hasSuffix("/") { name.removeLast() }
        name = name.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }
}

public enum GitGlobal {
    private static var git: GitRunner { GitRunner(directory: FileManager.default.homeDirectoryForCurrentUser) }

    /// Cancelling terminates git, which removes the incomplete clone.
    /// - Parameter environment: Further variables, such as those of an `AskPassServer`.
    public static func clone(_ options: CloneOptions, environment: [String: String] = [:], progress: @escaping @Sendable (String) -> Void) async throws {
        var arguments = ["clone", "--progress"]
        if options.includesSubmodules { arguments.append("--recurse-submodules") }
        if options.depth > 0 { arguments.append("--depth=\(options.depth)") }
        if !options.branch.isEmpty { arguments.append("--branch=\(options.branch)") }
        try await git.adding(environment).forRemote().run(arguments + ["--", options.url, options.destination], progress: progress)
    }

    public static func version() async throws -> String { try await git.text(["--version"]) }
    /// Empty if not set.
    public static func config(_ key: String) async throws -> String {
        try await git.text(["config", "--global", "--get", key], acceptedExitCodes: [0, 1])
    }
    public static func setConfig(_ key: String, _ value: String) async throws {
        try await git.run(["config", "--global", key, value])
    }
}
