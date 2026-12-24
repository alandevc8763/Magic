import Foundation

public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable { case context, added, removed, noNewline }
    public let kind: Kind
    /// Without the leading marker and line feed.
    public let text: String
    public let oldNumber: Int?
    public let newNumber: Int?
}

public struct DiffHunk: Sendable, Equatable {
    public let oldStart: Int
    public let newStart: Int
    public let header: String
    public let lines: [DiffLine]
}

public struct LineRef: Hashable, Sendable {
    public let hunk: Int
    public let line: Int
    public init(hunk: Int, line: Int) { self.hunk = hunk; self.line = line }
}

public struct FileDiff: Sendable, Equatable {
    public var header: [String] = []
    public var hunks: [DiffHunk] = []
    public var isBinary = false
    /// Both versions of a picture.
    public var images: FileImages?
    public var ignoresSpace = false
    private var isUTF8 = true

    public init() {}

    public init(_ data: Data) {
        // Latin-1 maps every byte to one scalar, so content in any other encoding survives a round trip into a patch.
        isUTF8 = String(validatingUTF8: data.map { CChar(bitPattern: $0 == 0 ? 1 : $0) } + [0]) != nil
        var oldNumber = 0, newNumber = 0, start: (Int, Int, String)?
        var current: [DiffLine] = []
        func flush(_ hunks: inout [DiffHunk]) {
            if let start { hunks.append(DiffHunk(oldStart: start.0, newStart: start.1, header: start.2, lines: current)) }
            current = []
        }
        // Splitting bytes, not characters: Swift treats CR LF as one character.
        var rows = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if rows.last?.isEmpty == true { rows.removeLast() }
        for row in rows {
            let line = decode(row)
            if row.starts(with: Array("@@ ".utf8)) {
                flush(&hunks)
                let numbers = line.split(separator: " ")
                func first(_ i: Int) -> Int {
                    guard numbers.count > i else { return 0 }
                    return Int(numbers[i].dropFirst().split(separator: ",")[0]) ?? 0
                }
                oldNumber = first(1)
                newNumber = first(2)
                start = (oldNumber, newNumber, line)
            } else if start == nil {
                if line.hasPrefix("Binary files ") || line == "GIT binary patch" { isBinary = true }
                header.append(line)
            } else {
                let text = decode(row.dropFirst())
                switch row.first {
                case UInt8(ascii: "+"):
                    current.append(DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: newNumber))
                    newNumber += 1
                case UInt8(ascii: "-"):
                    current.append(DiffLine(kind: .removed, text: text, oldNumber: oldNumber, newNumber: nil))
                    oldNumber += 1
                case UInt8(ascii: "\\"):
                    current.append(DiffLine(kind: .noNewline, text: text, oldNumber: nil, newNumber: nil))
                default:
                    current.append(DiffLine(kind: .context, text: text, oldNumber: oldNumber, newNumber: newNumber))
                    oldNumber += 1
                    newNumber += 1
                }
            }
        }
        flush(&hunks)
    }

    private func decode(_ bytes: Data) -> String {
        isUTF8 ? String(decoding: bytes, as: UTF8.self) : String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    public var changedLines: Set<LineRef> {
        var result: Set<LineRef> = []
        for (h, hunk) in hunks.enumerated() {
            for (l, line) in hunk.lines.enumerated() where line.kind == .added || line.kind == .removed {
                result.insert(LineRef(hunk: h, line: l))
            }
        }
        return result
    }

    /// Creates a patch containing only the selected changes.
    /// - Parameter reverse: The patch is going to be applied with `--reverse`, i.e. to unstage.
    public func patch(selecting selection: Set<LineRef>, reverse: Bool) -> Data? {
        // Its context can differ from both files.
        guard !ignoresSpace else { return nil }
        let all = changedLines
        let chosen = selection.intersection(all)
        guard !chosen.isEmpty else { return nil }
        var output: [String] = chosen == all ? header : partialHeader(reverse: reverse)
        var shift = 0

        for (h, hunk) in hunks.enumerated() {
            guard chosen.contains(where: { $0.hunk == h }) else { continue }
            var body: [String] = []
            var oldCount = 0, newCount = 0, dropped = false
            for (l, line) in hunk.lines.enumerated() {
                let selected = chosen.contains(LineRef(hunk: h, line: l))
                // An unselected change is either absent from the side the patch is applied to, or part of its context.
                switch line.kind {
                case .noNewline:
                    if !dropped { body.append("\\" + line.text) }
                    continue
                case .context:
                    body.append(" " + line.text); oldCount += 1; newCount += 1; dropped = false
                case .added:
                    dropped = !selected && !reverse
                    if selected { body.append("+" + line.text); newCount += 1 }
                    else if reverse { body.append(" " + line.text); oldCount += 1; newCount += 1 }
                case .removed:
                    dropped = !selected && reverse
                    if selected { body.append("-" + line.text); oldCount += 1 }
                    else if !reverse { body.append(" " + line.text); oldCount += 1; newCount += 1 }
                }
            }
            // The side the patch is applied to keeps its line numbers, the other one follows from the applied changes.
            var oldStart: Int, newStart: Int
            if reverse {
                newStart = newCount > 0 ? max(hunk.newStart, 1) : hunk.newStart
                oldStart = max(newStart - shift, oldCount > 0 ? 1 : 0)
            } else {
                oldStart = oldCount > 0 ? max(hunk.oldStart, 1) : hunk.oldStart
                newStart = max(oldStart + shift, newCount > 0 ? 1 : 0)
            }
            shift += newCount - oldCount
            output.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            output += body
        }
        let text = output.joined(separator: "\n") + "\n"
        return isUTF8 ? Data(text.utf8) : text.data(using: .isoLatin1)
    }

    /// A part of a change never creates, deletes, renames or changes the mode of a file,
    /// unless the file does not exist on the side the patch is applied to.
    private func partialHeader(reverse: Bool) -> [String] {
        let isNew = header.contains { $0.hasPrefix("new file mode") }
        let isDeleted = header.contains { $0.hasPrefix("deleted file mode") }
        if (isNew && !reverse) || (isDeleted && reverse) { return header }
        guard let old = header.last(where: { $0.hasPrefix("--- ") }),
              let new = header.last(where: { $0.hasPrefix("+++ ") }) else { return header }
        let name = String((isDeleted ? old : new).dropFirst(4))
        func side(_ letter: String) -> String {
            name.hasPrefix("\"") ? "\"" + letter + name.dropFirst(2) : letter + name.dropFirst(1)
        }
        return ["--- " + side("a"), "+++ " + side("b")]
    }
}
