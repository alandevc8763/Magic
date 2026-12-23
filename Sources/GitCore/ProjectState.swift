import Foundation

/// What the list of projects shows about a repository, read with a single git process.
public enum ProjectState: Equatable, Sendable {
    case ready(ProjectSummary)
    /// The folder is gone, or its volume is not mounted.
    case missing
    /// The folder is there, but git cannot read a repository in it.
    case unreadable

    public static func load(_ path: String) async -> ProjectState {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return .missing }
        guard let data = try? await GitRunner(directory: URL(fileURLWithPath: path)).run(GitRepository.statusArguments, readOnly: true) else {
            return .unreadable
        }
        return .ready(ProjectSummary(Parsers.status(data)))
    }
}

public struct ProjectSummary: Equatable, Sendable {
    /// `nil` when HEAD is detached.
    public let branch: String?
    public let head: ObjectID?
    public let changes: Int
    /// Compared with the upstream branch as of the last fetch.
    public let ahead: Int
    public let behind: Int

    init(_ status: WorkingStatus) {
        branch = status.branch
        head = status.head
        changes = status.changeCount
        ahead = status.ahead
        behind = status.behind
    }
}
