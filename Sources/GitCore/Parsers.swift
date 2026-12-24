import Foundation

/// Incremental parser for the NUL separated log, tolerating records split across chunks.
public struct LogParser: Sendable {
    public static let format = "%H%x00%P%x00%aN%x00%aE%x00%at%x00%s"
    private static let fieldCount = 6

    private var pending: [UInt8] = []
    private var people: [String: String] = [:]

    public init() {}

    public mutating func append(_ data: Data) -> [Commit] {
        pending.append(contentsOf: data)
        return drain(atEnd: false)
    }

    public mutating func finish() -> [Commit] {
        // "format:" separates records instead of terminating them, so the last field lacks its NUL.
        guard !pending.isEmpty else { return [] }
        pending.append(0)
        return drain(atEnd: true)
    }

    private mutating func drain(atEnd: Bool) -> [Commit] {
        var commits: [Commit] = []
        var consumed = 0
        var names = people
        pending.withUnsafeBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return }
            var ends = [Int](repeating: 0, count: Self.fieldCount)
            while true {
                var position = consumed
                for field in 0..<Self.fieldCount {
                    guard position < bytes.count,
                          let hit = memchr(base + position, 0, bytes.count - position) else { return }
                    let end = UnsafeRawPointer(hit) - UnsafeRawPointer(base)
                    ends[field] = end
                    position = end + 1
                }
                func slice(_ field: Int) -> UnsafeBufferPointer<UInt8> {
                    let start = field == 0 ? consumed : ends[field - 1] + 1
                    return UnsafeBufferPointer(start: base + start, count: ends[field] - start)
                }
                func shared(_ field: Int) -> String {
                    let value = String(decoding: slice(field), as: UTF8.self)
                    if let known = names[value] { return known }
                    names[value] = value
                    return value
                }
                if let id = ObjectID(hex: slice(0)) {
                    let parentBytes = slice(1)
                    var parents: [ObjectID] = []
                    let width = ends[0] - consumed
                    var offset = 0
                    while offset + width <= parentBytes.count {
                        if let parent = ObjectID(hex: UnsafeBufferPointer(rebasing: parentBytes[offset..<offset + width])) {
                            parents.append(parent)
                        }
                        offset += width + 1
                    }
                    commits.append(Commit(id: id, parents: parents, author: shared(2), email: shared(3),
                                          time: Int(String(decoding: slice(4), as: UTF8.self)) ?? 0,
                                          subject: String(decoding: slice(5), as: UTF8.self)))
                }
                consumed = position
            }
        }
        people = names
        pending.removeFirst(consumed)
        return commits
    }
}

enum Parsers {
    static func fields(_ data: Data) -> [String] {
        var parts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    /// Parses `git status --porcelain=v2 --branch -z`.
    static func status(_ data: Data) -> WorkingStatus {
        var result = WorkingStatus()
        let records = fields(data)
        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            switch record.first {
            case "#":
                let parts = record.split(separator: " ").map(String.init)
                guard parts.count >= 3 else { continue }
                switch parts[1] {
                case "branch.oid": result.head = ObjectID(parts[2])
                case "branch.head": result.branch = parts[2] == "(detached)" ? nil : parts[2]
                case "branch.upstream": result.upstream = parts[2]
                case "branch.ab" where parts.count == 4:
                    result.ahead = Int(parts[2].dropFirst()) ?? 0
                    result.behind = Int(parts[3].dropFirst()) ?? 0
                default: break
                }
            case "1", "2":
                let isRename = record.first == "2"
                let parts = record.split(separator: " ", maxSplits: isRename ? 9 : 8, omittingEmptySubsequences: false)
                guard parts.count == (isRename ? 10 : 9) else { continue }
                let path = String(parts.last!)
                var original: String?
                if isRename, index < records.count {
                    original = records[index]
                    index += 1
                }
                let codes = Array(parts[1])
                func change(_ code: Character) -> FileChange? {
                    guard code != ".", let kind = ChangeKind(rawValue: String(code)) else { return nil }
                    return FileChange(path: path, originalPath: kind == .renamed ? original : nil, kind: kind)
                }
                if let staged = change(codes[0]) { result.staged.append(staged) }
                if let unstaged = change(codes[1]) { result.unstaged.append(unstaged) }
            case "u":
                let parts = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                var file = FileChange(path: String(parts[10]), kind: .conflicted)
                // The modes of the common version, ours and theirs.
                file.isDeletedByUs = parts[4] == "000000"
                file.isDeletedByThem = parts[5] == "000000"
                result.conflicts.append(file)
            case "?":
                result.unstaged.append(FileChange(path: String(record.dropFirst(2)), kind: .untracked))
            default: break
            }
        }
        return result
    }

    /// Parses `--name-status -z`.
    static func nameStatus(_ data: Data) -> [FileChange] {
        let records = fields(data)
        var files: [FileChange] = []
        var index = 0
        while index + 1 < records.count {
            let code = records[index].first.map(String.init) ?? "M"
            let kind = ChangeKind(rawValue: code) ?? .modified
            if (kind == .renamed || kind == .copied), index + 2 < records.count {
                files.append(FileChange(path: records[index + 2], originalPath: records[index + 1], kind: kind))
                index += 3
            } else {
                files.append(FileChange(path: records[index + 1], kind: kind))
                index += 2
            }
        }
        return files
    }

    static func refs(_ data: Data) -> [GitRef] {
        data.split(separator: 0x0A).compactMap { line in
            let parts = line.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            // A symbolic ref such as origin/HEAD only repeats another branch.
            guard parts.count == 6, parts[5].isEmpty,
                  let target = ObjectID(parts[1]) ?? ObjectID(parts[0]) else { return nil }
            let kind: GitRef.Kind
            if parts[2].hasPrefix("refs/heads/") { kind = .branch }
            else if parts[2].hasPrefix("refs/remotes/") { kind = .remote }
            else if parts[2].hasPrefix("refs/tags/") { kind = .tag }
            else { return nil }
            return GitRef(fullName: parts[2], kind: kind, target: target,
                          upstream: parts[3].isEmpty ? nil : parts[3], isHead: parts[4] == "*")
        }
    }
}
