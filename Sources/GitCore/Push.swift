import Foundation

/// A branch of a remote.
public struct PushTarget: Hashable, Sendable {
    public var remote: String
    public var branch: String
    public init(remote: String, branch: String) {
        self.remote = remote
        self.branch = branch
    }

    /// Splits "origin/main". The name of a remote can contain slashes as well, so the known ones are needed.
    public init?(upstream: String, remotes: [String]) {
        guard let remote = remotes.filter({ upstream.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return nil }
        self.init(remote: remote, branch: String(upstream.dropFirst(remote.count + 1)))
    }
}

public struct PushComparison: Equatable, Sendable {
    /// Commits the remote branch does not have, and the other way round, as of the last fetch.
    public let ahead: Int
    public let behind: Int
    public let isNewBranch: Bool
    public init(ahead: Int, behind: Int, isNewBranch: Bool) {
        self.ahead = ahead
        self.behind = behind
        self.isNewBranch = isNewBranch
    }
}

extension GitRepository {
    /// Where git would push the branch to: the configured push remote, else the upstream, else origin.
    public func defaultPushTarget(of branch: String, upstream: String?, remotes: [String]) async throws -> PushTarget? {
        let tracked = upstream.flatMap { PushTarget(upstream: $0, remotes: remotes) }
        for key in ["branch.\(branch).pushRemote", "remote.pushDefault"] {
            let remote = try await git.text(["config", "--get", key], acceptedExitCodes: [0, 1])
            if remotes.contains(remote) { return tracked?.remote == remote ? tracked : PushTarget(remote: remote, branch: branch) }
        }
        if let tracked { return tracked }
        return (remotes.contains("origin") ? "origin" : remotes.first).map { PushTarget(remote: $0, branch: branch) }
    }

    /// The address pushed to, without a password contained in it.
    public func pushURL(of remote: String) async throws -> String {
        let url = try await git.text(["remote", "get-url", "--push", remote])
        guard var parts = URLComponents(string: url), parts.password != nil else { return url }
        parts.password = nil
        return parts.string ?? ""
    }

    public func comparePush(of branch: String, to target: PushTarget) async throws -> PushComparison {
        let local = "refs/heads/" + branch, remote = "refs/remotes/\(target.remote)/\(target.branch)"
        guard try await !git.text(["for-each-ref", "--format=%(refname)", remote]).split(separator: "\n").contains(Substring(remote)) else {
            let counts = try await git.text(["rev-list", "--left-right", "--count", "\(remote)...\(local)", "--"]).split(separator: "\t").compactMap { Int($0) }
            return PushComparison(ahead: counts.last ?? 0, behind: counts.first ?? 0, isNewBranch: false)
        }
        let count = try await git.text(["rev-list", "--count", local, "--not", "--remotes=" + target.remote, "--"])
        return PushComparison(ahead: Int(count) ?? 0, behind: 0, isNewBranch: true)
    }

    /// Never forces: git rejects the push if the remote branch has other commits.
    public func push(_ branch: String, to target: PushTarget, setUpstream: Bool, tags: Bool) async throws {
        try await git.run(["push"] + (setUpstream ? ["--set-upstream"] : []) + (tags ? ["--tags"] : [])
            + ["--", target.remote, "refs/heads/\(branch):refs/heads/\(target.branch)"])
    }
}
