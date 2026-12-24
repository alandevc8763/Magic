import Foundation

/// A SHA-1 or SHA-256 object id, stored inline so that large histories do not allocate a string per id.
public struct ObjectID: Hashable, Sendable, CustomStringConvertible {
    private var w0: UInt64 = 0, w1: UInt64 = 0, w2: UInt64 = 0, w3: UInt64 = 0
    private var hexCount: UInt8 = 0

    public init?(hex: UnsafeBufferPointer<UInt8>) {
        guard hex.count == 40 || hex.count == 64 else { return nil }
        hexCount = UInt8(hex.count)
        for (i, byte) in hex.enumerated() {
            let nibble: UInt8
            switch byte {
            case 0x30...0x39: nibble = byte - 0x30
            case 0x61...0x66: nibble = byte - 0x61 + 10
            case 0x41...0x46: nibble = byte - 0x41 + 10
            default: return nil
            }
            switch i >> 4 {
            case 0: w0 = w0 << 4 | UInt64(nibble)
            case 1: w1 = w1 << 4 | UInt64(nibble)
            case 2: w2 = w2 << 4 | UInt64(nibble)
            default: w3 = w3 << 4 | UInt64(nibble)
            }
        }
    }

    public init?(_ string: String) {
        let parsed = Array(string.utf8).withUnsafeBufferPointer { ObjectID(hex: $0) }
        guard let parsed else { return nil }
        self = parsed
    }

    // Object ids are uniformly distributed, the first word is a sufficient hash.
    public func hash(into hasher: inout Hasher) { hasher.combine(w0) }

    public var description: String {
        func hex(_ value: UInt64, _ digits: Int) -> String {
            let s = String(value, radix: 16)
            return String(repeating: "0", count: digits - s.count) + s
        }
        let head = hex(w0, 16) + hex(w1, 16)
        return hexCount == 40 ? head + hex(w2, 8) : head + hex(w2, 16) + hex(w3, 16)
    }

    public var short: String { String(description.prefix(8)) }
}

public struct Commit: Sendable, Identifiable {
    public let id: ObjectID
    public let parents: [ObjectID]
    public let author: String
    public let email: String
    public let time: Int
    public let subject: String
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    public init(id: ObjectID, parents: [ObjectID], author: String, email: String, time: Int, subject: String) {
        self.id = id
        self.parents = parents
        self.author = author
        self.email = email
        self.time = time
        self.subject = subject
    }
}

public struct HistoryRow: Sendable, Identifiable {
    public let commit: Commit
    public let graph: GraphRow
    public var id: ObjectID { commit.id }
}

public struct GitRef: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable { case branch, remote, tag }
    public let fullName: String
    public let kind: Kind
    /// The commit the ref resolves to; annotated tags are peeled.
    public let target: ObjectID
    public let upstream: String?
    public let isHead: Bool
    public var id: String { fullName }

    public var name: String {
        let prefix: String
        switch kind {
        case .branch: prefix = "refs/heads/"
        case .remote: prefix = "refs/remotes/"
        case .tag: prefix = "refs/tags/"
        }
        return String(fullName.dropFirst(prefix.count))
    }
}

public struct Stash: Sendable, Hashable, Identifiable {
    public let selector: String
    public let target: ObjectID
    public let message: String
    public var id: String { selector }
}

public enum ChangeKind: String, Sendable {
    case added = "A", modified = "M", deleted = "D", renamed = "R", copied = "C", typeChanged = "T"
    case untracked = "?", conflicted = "U"
}

public struct FileChange: Sendable, Hashable, Identifiable {
    public let path: String
    public let originalPath: String?
    public let kind: ChangeKind
    /// Which side of a conflict does not have the file.
    public var isDeletedByUs = false, isDeletedByThem = false
    public var id: String { path }

    public init(path: String, originalPath: String? = nil, kind: ChangeKind) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
    }

    /// Both sides of a rename, so that it is staged, unstaged and diffed as one change.
    public var allPaths: [String] { originalPath.map { [$0, path] } ?? [path] }
}

public struct WorkingStatus: Sendable, Equatable {
    public var head: ObjectID?
    /// `nil` when HEAD is detached.
    public var branch: String?
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var staged: [FileChange] = []
    public var unstaged: [FileChange] = []
    public var conflicts: [FileChange] = []
    public init() {}
    public var changeCount: Int { Set((staged + unstaged + conflicts).map(\.path)).count }
}

public enum OngoingOperation: String, Sendable {
    case merge, rebase, cherryPick = "cherry-pick", revert
}

public struct CommitDetails: Sendable {
    public let id: ObjectID
    public let message: String
    public let author: String
    public let files: [FileChange]
}
