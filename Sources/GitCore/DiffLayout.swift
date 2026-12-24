import Foundation

/// The versions of a picture before and after a change.
public struct FileImages: Sendable, Equatable {
    public let old: Data?
    public let new: Data?
    public init(old: Data?, new: Data?) { self.old = old; self.new = new }
    static let sizeLimit = 50 << 20
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp", "ico", "icns", "psd"]
    static func isImage(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }
}

/// Two lines shown next to each other, as indexes into the lines of a hunk.
public struct LinePair: Equatable, Sendable {
    public let old: Int?
    public let new: Int?
    public init(old: Int?, new: Int?) { self.old = old; self.new = new }
}

extension DiffHunk {
    /// All lines in the order of a side by side view. A removed line is next to the added one which has replaced it.
    public var pairs: [LinePair] {
        var result: [LinePair] = [], old: [Int] = [], new: [Int] = []
        func flush() {
            for i in 0..<max(old.count, new.count) { result.append(LinePair(old: i < old.count ? old[i] : nil, new: i < new.count ? new[i] : nil)) }
            old = []
            new = []
        }
        for (i, line) in lines.enumerated() {
            switch line.kind {
            case .removed:
                if !new.isEmpty { flush() }
                old.append(i)
            case .added: new.append(i)
            case .context:
                flush()
                result.append(LinePair(old: i, new: i))
            case .noNewline:
                // It belongs to the line above.
                switch i > 0 ? lines[i - 1].kind : .context {
                case .removed: old.append(i)
                case .added: new.append(i)
                default: result.append(LinePair(old: i, new: i))
                }
            }
        }
        flush()
        return result
    }
}

/// Finds what has changed within a line.
public enum LineChanges {
    /// UTF-16 offsets of the changed parts. Nothing if the lines have so little in common that marking everything would not help.
    public static func between(_ old: String, _ new: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        let a = tokens(old), b = tokens(new)
        // The time grows with the product of the lengths.
        guard old != new, a.count <= 400, b.count <= 400 else { return ([], []) }
        var removed = Set<Int>(), added = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): added.insert(i)
            }
        }
        func letters(_ tokens: [Substring], _ without: Set<Int>) -> Int {
            tokens.enumerated().reduce(0) { $0 + (without.contains($1.offset) || $1.element.allSatisfy { !$0.isLetter && !$0.isNumber } ? 0 : $1.element.count) }
        }
        let common = letters(a, removed), longest = max(letters(a, []), letters(b, []))
        guard longest == 0 || common * 3 >= longest else { return ([], []) }
        return (ranges(a, removed), ranges(b, added))
    }

    /// Words, runs of white space, and single other characters.
    private static func tokens(_ text: String) -> [Substring] {
        enum Kind { case word, space, other }
        func kind(_ c: Character) -> Kind {
            // Chinese and Japanese have no spaces between words, so each character is one.
            if let scalar = c.unicodeScalars.first, scalar.value >= 0x2E80 { return .other }
            return c.isLetter || c.isNumber || c == "_" ? .word : c.isWhitespace ? .space : .other
        }
        var result: [Substring] = [], start = text.startIndex
        while start < text.endIndex {
            let first = kind(text[start])
            var end = text.index(after: start)
            while first != .other, end < text.endIndex, kind(text[end]) == first { end = text.index(after: end) }
            result.append(text[start..<end])
            start = end
        }
        return result
    }

    private static func ranges(_ tokens: [Substring], _ changed: Set<Int>) -> [Range<Int>] {
        var result: [Range<Int>] = [], offset = 0
        for (i, token) in tokens.enumerated() {
            let end = offset + token.utf16.count
            if changed.contains(i) {
                if let last = result.last, last.upperBound == offset { result[result.count - 1] = last.lowerBound..<end } else { result.append(offset..<end) }
            }
            offset = end
        }
        return result
    }
}
