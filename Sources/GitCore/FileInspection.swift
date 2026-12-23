import Foundation

public struct FileRevision: Sendable, Identifiable {
    public let commit: Commit
    /// The change of the file, under the name it had in this commit.
    public let change: FileChange
    public var id: ObjectID { commit.id }
}

public struct BlameCommit: Sendable, Equatable {
    public let id: ObjectID
    public let author: String
    public let time: Int
    public let summary: String
    /// The version of the file before this commit, `nil` if the commit created it.
    public let previous: ObjectID?
    public let previousPath: String?
    public let isUncommitted: Bool
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }
}

public struct Blame: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        /// Index into `commits`.
        public let commit: Int
        public let text: String
    }
    public var commits: [BlameCommit] = []
    public var lines: [Line] = []

    /// Parses `git blame --porcelain`, which describes a commit only where it occurs first.
    init(_ data: Data) {
        var indexes: [ObjectID: Int] = [:]
        var id: ObjectID?
        var values: [String: String] = [:]
        for row in data.split(separator: 0x0A, omittingEmptySubsequences: false) {
            if row.first == 9 {
                guard let current = id else { continue }
                if indexes[current] == nil {
                    let previous = values["previous"]?.split(separator: " ", maxSplits: 1).map(String.init) ?? []
                    indexes[current] = commits.count
                    commits.append(BlameCommit(
                        id: current, author: values["author"] ?? "", time: Int(values["author-time"] ?? "") ?? 0,
                        summary: values["summary"] ?? "", previous: previous.first.flatMap { ObjectID($0) },
                        previousPath: previous.count == 2 ? Self.unquote(previous[1]) : nil,
                        isUncommitted: current.description.allSatisfy { $0 == "0" }))
                }
                lines.append(Line(commit: indexes[current]!, text: String(decoding: row.dropFirst(), as: UTF8.self)))
                id = nil
                values = [:]
            } else {
                let parts = String(decoding: row, as: UTF8.self).split(separator: " ", maxSplits: 1).map(String.init)
                guard let key = parts.first else { continue }
                if id == nil { id = ObjectID(key) } else { values[key] = parts.count == 2 ? parts[1] : "" }
            }
        }
    }

    /// Reverts the C style quoting of unusual paths. core.quotePath is off, so only a few escapes remain.
    private static func unquote(_ path: String) -> String {
        guard path.hasPrefix("\""), path.hasSuffix("\""), path.count > 1 else { return path }
        return path.dropFirst().dropLast().replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}

extension GitRepository {
    /// Commits changing a file, across renames.
    public func fileHistory(_ path: String, limit: Int = 5000) async throws -> [FileRevision] {
        // The marker separates the commits, as --name-status with -z appends a varying number of fields.
        let marker = "\u{1}\u{2}"
        let data = try await git.run(["--literal-pathspecs", "log", "-z", "--follow", "--no-show-signature", "--no-color",
                                      "--max-count=\(limit)", "--name-status", "-M",
                                      "--format=%x01%x02" + LogParser.format + "%x00", "--", path], readOnly: true)
        return String(decoding: data, as: UTF8.self).components(separatedBy: marker).dropFirst().compactMap { record in
            let fields = record.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 6, let id = ObjectID(fields[0]) else { return nil }
            let commit = Commit(id: id, parents: fields[1].split(separator: " ").compactMap { ObjectID(String($0)) },
                                author: fields[2], email: fields[3], time: Int(fields[4]) ?? 0, subject: fields[5])
            let names = fields[6...].map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
            guard let change = Parsers.nameStatus(Data(names.joined(separator: "\0").utf8)).first else { return nil }
            return FileRevision(commit: commit, change: change)
        }
    }

    /// - Parameter revision: `nil` includes the uncommitted changes.
    public func blame(_ path: String, at revision: ObjectID?) async throws -> Blame {
        Blame(try await git.run(["-c", "core.quotePath=false", "blame", "--porcelain"]
                                + (revision.map { [$0.description] } ?? []) + ["--", path], readOnly: true))
    }

    public func trackedFiles() async throws -> [String] {
        Parsers.fields(try await git.run(["ls-files", "-z"], readOnly: true))
    }
}
