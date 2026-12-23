import Foundation

public enum IgnoreScope: Sendable {
    /// .gitignore, which is committed and applies to everybody.
    case repository
    /// .git/info/exclude, which is not shared.
    case local
}

public enum IgnoreRule {
    /// Exactly this file.
    public static func file(_ path: String) -> String { "/" + escaped(path) }
    /// `nil` for a file in the root.
    public static func folder(of path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : "/" + escaped(folder) + "/"
    }
    public static func fileExtension(of path: String) -> String? {
        let value = (path as NSString).pathExtension
        return value.isEmpty ? nil : "*." + escaped(value)
    }

    private static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\*?[".contains(character) { result.append("\\") }
            result.append(character)
        }
        // Git ignores spaces at the end of a line.
        let trailing = result.reversed().prefix { $0 == " " }.count
        return result.dropLast(trailing) + String(repeating: "\\ ", count: trailing)
    }
}

extension GitRepository {
    /// Adds the rules which are not there yet, and leaves the rest of the file as it is.
    public func ignore(_ rules: [String], scope: IgnoreScope) throws {
        let file = scope == .repository ? root.appendingPathComponent(".gitignore") : commonDirectory.appendingPathComponent("info/exclude")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        let existing = Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
        // A name with a line break cannot be expressed.
        let new = rules.filter { !existing.contains($0) && !$0.contains(where: \.isNewline) }
        guard !new.isEmpty else { return }
        if let last = data.last, last != 0x0A { data.append(0x0A) }
        data.append(Data((new.joined(separator: "\n") + "\n").utf8))
        // Not atomically, as that would replace a symbolic link.
        try data.write(to: file)
    }
}
