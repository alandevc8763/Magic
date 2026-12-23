import Foundation

public enum ResetMode: String, CaseIterable, Sendable { case soft, mixed, hard }

public enum ResetError: LocalizedError {
    case otherBranch(String)
    public var errorDescription: String? {
        switch self {
        case .otherBranch(let name): return L("“\(name)” is no longer the current branch.")
        }
    }
}

extension GitRepository {
    /// Number of commits of the current branch which are not part of its history after a reset.
    public func commitsLost(byResettingTo id: ObjectID) async throws -> Int {
        Int(try await git.text(["rev-list", "--count", "\(id)..HEAD", "--"])) ?? 0
    }

    /// Moves the branch, which must still be the current one: it can have been switched in a terminal meanwhile.
    public func reset(_ branch: String, to id: ObjectID, mode: ResetMode) async throws {
        guard try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1]) == "refs/heads/" + branch else {
            throw ResetError.otherBranch(branch)
        }
        try await git.run(["reset", "--quiet", "--" + mode.rawValue, id.description, "--"])
    }

    /// Takes the changes of a patch back in the working tree. Fails, without changing anything, if the file is different meanwhile.
    public func discard(_ patch: Data) async throws {
        try await git.run(["apply", "--reverse", "--whitespace=nowarn", "-"], input: patch)
    }
}
