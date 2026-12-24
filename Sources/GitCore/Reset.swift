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
        let text = try await git.text(["rev-list", "--count", "\(id)..HEAD", "--"])
        guard let count = Int(text) else { throw GitError(command: "git rev-list", exitCode: 0, message: text) }
        return count
    }

    /// Moves the branch, which must still be the current one: it can have been switched in a terminal meanwhile.
    public func reset(_ branch: String, to id: ObjectID, mode: ResetMode) async throws {
        guard try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1]) == "refs/heads/" + branch else {
            throw ResetError.otherBranch(branch)
        }
        let isHard = mode == .hard
        let overwritten = isHard ? try await untrackedFiles(overwrittenBy: id.description) : []
        try await undoable(.reset, branch, hasFiles: isHard, isDestructive: true, movesHead: false, overwritten: overwritten) {
            try await git.run(["reset", "--quiet", "--" + mode.rawValue, id.description, "--"])
        }
    }

    /// Takes the changes of a patch back in the working tree. Fails, without changing anything, if the file is different meanwhile.
    public func discard(_ patch: Data, in file: FileChange) async throws {
        try await undoable(.discard, file.path, isDestructive: true, movesHead: false, paths: [file.path], untracked: file.kind == .untracked ? [file.path] : []) {
            try await git.run(["apply", "--reverse", "--whitespace=nowarn", "-"], input: patch)
        }
    }
}
