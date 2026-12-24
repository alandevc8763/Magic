import Foundation

/// What a fetch has brought for a branch of a remote.
public struct RemoteBranchChange: Hashable, Sendable, Identifiable {
    /// With the remote, like "origin/main".
    public let name: String
    public let target: ObjectID
    public var newCommits: Int
    public var isNewBranch: Bool
    public var id: String { name }
    public init(name: String, target: ObjectID, newCommits: Int, isNewBranch: Bool) {
        self.name = name
        self.target = target
        self.newCommits = newCommits
        self.isNewBranch = isNewBranch
    }
}

public struct FetchResult: Sendable {
    /// The remote branches which are new or have new commits.
    public var changes: [RemoteBranchChange] = []
    /// Also set if only one of several remotes has failed, or if the fetch was cancelled.
    public var failure: Error?
    public init(changes: [RemoteBranchChange] = [], failure: Error? = nil) {
        self.changes = changes
        self.failure = failure
    }
}

extension GitRepository {
    /// Fetches from all remotes, and forgets the remote branches which are gone there.
    /// - Parameter asking: False fails instead of asking for a password, for a fetch nobody has requested.
    @discardableResult
    public func fetch(asking: Bool = true) async throws -> FetchResult {
        let before = try await remoteBranches(), remotes = try await remotes()
        @Sendable func remote(of name: String) -> String? { PushTarget(upstream: name, remotes: remotes)?.remote }
        let known = Set(before.keys.compactMap(remote))
        let arguments = ["fetch", "--all"] + (try await canPrune() ? ["--prune"] : [])
        let runner = try await remoteGit(asking: asking)
        var result = FetchResult()
        do {
            // Nobody is there to cancel a fetch in the background, whatever it hangs in.
            if asking { try await runner.run(arguments) } else { try await runner.run(arguments + ["--progress"], silenceLimit: 120) }
        } catch { result.failure = error }
        // The other remotes have been fetched, even if one cannot be reached. This is told after cancelling, too.
        result.changes = try await Task { [before] in
            try await self.changes(since: before) { name in remote(of: name).map(known.contains) ?? false }
        }.value
        return result
    }

    private func changes(since before: [String: ObjectID], isKnown: (String) -> Bool) async throws -> [RemoteBranchChange] {
        var changes: [RemoteBranchChange] = []
        for (name, target) in try await remoteBranches().sorted(by: { $0.key < $1.key }) where before[name] != target {
            guard let old = before[name] else {
                // Everything is new when a remote is fetched for the first time, which is not worth telling.
                if isKnown(name) {
                    changes.append(RemoteBranchChange(name: name, target: target, newCommits: 0, isNewBranch: true))
                }
                continue
            }
            // Zero if the branch was only set back.
            let count = Int(try await git.text(["rev-list", "--count", "\(old)..\(target)", "--"])) ?? 0
            if count > 0 { changes.append(RemoteBranchChange(name: name, target: target, newCommits: count, isNewBranch: false)) }
        }
        return changes
    }

    private func remoteBranches() async throws -> [String: ObjectID] {
        Dictionary(try await refs().filter { $0.kind == .remote }.map { ($0.name, $0.target) }) { $1 }
    }

    /// Pruning deletes whatever a remote is fetched into. In a mirror, for example, these are the local branches and tags.
    private func canPrune() async throws -> Bool {
        let specs = try await git.text(["config", "--get-regexp", #"^remote\..*\.fetch$"#], acceptedExitCodes: [0, 1])
        return specs.split(separator: "\n").allSatisfy { line in
            guard let spec = line.split(separator: " ").last, !spec.hasPrefix("^") else { return true }
            let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
            return parts.count < 2 || parts[1].isEmpty || parts[1].hasPrefix("refs/remotes/")
        }
    }
}
