import Foundation

/// The state before a command which moves the branch, replaces files or deletes something.
///
/// It is kept in the repository, below refs/magic/undo, for a month: "<id>/state" is a commit whose tree has the files and whose message
/// has the `Record`. Its parents are HEAD, and a commit with the index. "<id>/object" is what a deleted branch, tag or stash pointed to.
/// Not below refs/worktree: git gc in another worktree would delete the objects.
public struct RestorePoint: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case discard, reset, merge, rebase, pull, cherryPick, revert, commit, amend, deleteBranch, deleteTag, dropStash
    }
    struct Record: Codable, Equatable {
        let kind: Kind
        /// A branch, a file or the subject of a commit.
        var detail: String
        /// Undoing is saved as well, so that it can be undone.
        var isUndo = false
        /// Worktrees share their refs.
        var root: String
        var branch: String?
        var head: String?
        var hasIndex = false
        /// The files are a part of the state, not only the branch and the index.
        var hasFiles = false
        /// Only these files are restored, and the branch stays.
        var paths: [String]?
        /// Too big to be saved.
        var skipped = 0
        /// The deleted ref, or "stash".
        var ref: String?
        var upstream: String?
    }
    public let id: String
    let record: Record

    public var kind: Kind { record.kind }
    public var detail: String { record.detail }
    public var isUndo: Bool { record.isUndo }
    public var branch: String? { record.branch }
    /// Files too big to be saved. They are in the Trash.
    public var skippedFiles: Int { record.skipped }
    /// The number of files if only files are restored.
    public var fileCount: Int? { record.paths?.count }
    public var restoresRef: Bool { record.ref != nil }
    public var replacesFiles: Bool { record.hasFiles && record.paths == nil }
    public var date: Date { Date(timeIntervalSince1970: (Double(id.prefix { $0 != "-" }) ?? 0) / 1000) }
}

/// What going back to a state means for the current one.
public struct UndoPreview: Equatable, Sendable {
    /// "1234567 Subject", or `nil` if the branch does not move.
    public var head: String?
    /// Commits which leave the branch.
    public var leaving = 0
}

public enum UndoError: LocalizedError {
    case operationInProgress, otherBranch(String?), tooBig(String), notSaved(String)
    public var errorDescription: String? {
        switch self {
        case .operationInProgress: return L("Finish or abort the operation in progress first.")
        case .otherBranch(let name?): return L("This belongs to the branch “\(name)”. Switch to it first.")
        case .otherBranch(nil): return L("HEAD was detached at that time. Check out a commit instead of a branch first.")
        case .tooBig(let path): return L("The untracked file “\(path)” would be overwritten and is too big to be saved. Move it elsewhere first.")
        case .notSaved(let reason): return L("Nothing has been changed, because the current state could not be saved: \(reason)")
        }
    }
}

extension GitRepository {
    private static let undoRefs = "refs/magic/undo/"
    private static let keptPoints = 50, keptSeconds = 30.0 * 86_400
    /// Bigger untracked files are not copied into the repository.
    private static let sizeLimit = 100 << 20
    private var saving: GitRunner {
        git.adding(["GIT_AUTHOR_NAME": "Magic", "GIT_AUTHOR_EMAIL": "magic@localhost", "GIT_COMMITTER_NAME": "Magic", "GIT_COMMITTER_EMAIL": "magic@localhost"])
    }

    // MARK: Saving

    /// Runs a command which can be undone afterwards.
    /// - Parameter isDestructive: The command does not run unless the state could be saved.
    /// - Parameter movesHead: There is nothing to undo if HEAD is still the same afterwards.
    func undoable(_ kind: RestorePoint.Kind, _ detail: String, hasFiles: Bool = true, isDestructive: Bool = false, movesHead: Bool = true,
                  paths: [String]? = nil, untracked: [String] = [], overwritten: [String] = [], _ command: () async throws -> Void) async throws {
        var point: RestorePoint?
        do {
            point = try await save(RestorePoint.Record(kind: kind, detail: detail, root: root.path, hasFiles: hasFiles, paths: paths), untracked: untracked, overwritten: overwritten)
        } catch {
            if isDestructive { throw error is UndoError ? error : UndoError.notSaved(error.localizedDescription) }
        }
        func isUnchanged() async -> Bool {
            guard let point, ongoingOperation() == nil else { return false }
            return await currentHead() == point.record.head
        }
        do { try await command() } catch {
            // A discard can have failed in the middle.
            if kind != .discard, let point, await isUnchanged() { try? await forget([point]) }
            throw error
        }
        if movesHead, let point, await isUnchanged() { try? await forget([point]) }
    }

    /// Runs a command which deletes a ref.
    func undoable(_ kind: RestorePoint.Kind, _ detail: String, deleting ref: String, object: String, upstream: String? = nil, _ command: () async throws -> Void) async throws {
        var record = RestorePoint.Record(kind: kind, detail: detail, root: root.path)
        record.ref = ref
        record.upstream = upstream
        let point = try await save(record, object: object)
        do { try await command() } catch {
            try? await forget([point])
            throw error
        }
    }

    private func currentHead() async -> String? {
        let head = try? await git.text(["rev-parse", "--quiet", "--verify", "HEAD"], acceptedExitCodes: [0, 1])
        return head?.isEmpty == false ? head : nil
    }
    private func currentBranch() async throws -> String? {
        let name = try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1])
        return name.isEmpty ? nil : name.replacingOccurrences(of: "refs/heads/", with: "", options: .anchored)
    }

    /// - Parameter untracked: Files saved unless they are too big, because they are kept elsewhere.
    /// - Parameter overwritten: Untracked files which have to be saved.
    private func save(_ record: RestorePoint.Record, untracked: [String] = [], overwritten: [String] = [], object: String? = nil) async throws -> RestorePoint {
        var record = record
        record.head = await currentHead()
        record.branch = try await currentBranch()
        let parent = record.head.map { ["-p", $0] } ?? []
        let id = String(Int(Date().timeIntervalSince1970 * 1000)) + "-" + String(UInt32.random(in: 0x1000...0xFFFF), radix: 16)
        var refs = [(Self.undoRefs + id + "/state", "")]

        var tree: String, parents = parent
        if let object {
            tree = try await git.text(["hash-object", "-t", "tree", "-w", "/dev/null"])
            refs.append((Self.undoRefs + id + "/object", object))
            parents = []
        } else {
            // Fails while there are conflicts, which no tree can contain.
            let index = try? await git.text(["write-tree"])
            if let index {
                record.hasIndex = true
                parents += ["-p", try await saving.text(["commit-tree", index] + parent + ["-m", "index"])]
            }
            if record.hasFiles {
                let small = untracked.filter { size($0) <= Self.sizeLimit }
                record.skipped = untracked.count - small.count
                if let big = overwritten.first(where: { size($0) > Self.sizeLimit }) { throw UndoError.tooBig(big) }
                tree = try await workingTree(adding: small + overwritten)
            } else if let index { tree = index } else { tree = try await git.text(["rev-parse", "HEAD^{tree}"]) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let message = try encoder.encode(record)
        let commit = String(decoding: try await saving.run(["-c", "i18n.commitEncoding=UTF-8", "commit-tree", tree] + parents + ["-F", "-"], input: message), as: UTF8.self)
        refs[0].1 = commit.trimmingCharacters(in: .newlines)
        try await updateRefs(refs.map { "create \($0.0) \($0.1)" })
        // Tidying up must not get in the way.
        try? await forgetOld()
        return RestorePoint(id: id, record: record)
    }

    private func size(_ path: String) -> Int {
        let values = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)
        return values?[.size] as? Int ?? 0
    }

    /// The tracked files as they are now, including those of a conflict, and further ones. The index stays as it is.
    private func workingTree(adding extra: [String]) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("magic-index-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("index"), index = gitDirectory.appendingPathComponent("index")
        if FileManager.default.fileExists(atPath: index.path) { try FileManager.default.copyItem(at: index, to: copy) }
        let runner = git.adding(["GIT_INDEX_FILE": copy.path])
        // A file removed from the index only, which a reset would take away.
        let unindexed = record(try await git.run(["diff", "--cached", "--name-only", "--no-renames", "--diff-filter=D", "-z"], readOnly: true)).filter(exists)
        try await runner.run(["-c", "core.safecrlf=false", "add", "--update", "--", ":/"])
        // A nested repository, which is listed as a folder, is none of the files.
        let files = Array(Set(extra + unindexed)).filter { !$0.hasSuffix("/") && exists($0) }
        if !files.isEmpty {
            try await runner.run(["--literal-pathspecs", "-c", "core.safecrlf=false", "add", "--force", "--pathspec-from-file=-", "--pathspec-file-nul"],
                                 input: Data(files.joined(separator: "\0").utf8))
        }
        return String(decoding: try await runner.run(["write-tree"]), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func record(_ data: Data) -> [String] { Parsers.fields(data).filter { !$0.isEmpty } }
    private func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)) != nil
    }

    /// Untracked files where the tree has a file as well. Git replaces them without a warning.
    func untrackedFiles(overwrittenBy tree: String) async throws -> [String] {
        async let files = git.run(["ls-tree", "-r", "-z", "--name-only", "--full-tree", tree], readOnly: true)
        async let tracked = git.run(["ls-files", "-z"], readOnly: true)
        let known = Set(record(try await tracked))
        return record(try await files).filter { !known.contains($0) && exists($0) && !isFolder($0) }
    }
    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func updateRefs(_ commands: [String]) async throws {
        guard !commands.isEmpty else { return }
        try await git.run(["update-ref", "--stdin"], input: Data((commands.joined(separator: "\n") + "\n").utf8))
    }

    // MARK: Restoring

    /// The latest one first.
    public func restorePoints() async throws -> [RestorePoint] {
        let text = try await git.text(["for-each-ref", "--sort=-refname", "--format=%(refname) %(contents:subject)", Self.undoRefs])
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].hasSuffix("/state"), let record = try? JSONDecoder().decode(RestorePoint.Record.self, from: Data(parts[1].utf8)),
                  record.root == root.path else { return nil }
            return RestorePoint(id: String(parts[0].dropFirst(Self.undoRefs.count).dropLast("/state".count)), record: record)
        }
    }

    /// Deletes what was saved for undoing.
    public func forget(_ points: [RestorePoint]) async throws {
        let refs = points.map { Self.undoRefs + $0.id + "/state" } + points.filter(\.restoresRef).map { Self.undoRefs + $0.id + "/object" }
        try await updateRefs(refs.map { "delete \($0)" })
    }

    private func forgetOld() async throws {
        let points = try await restorePoints()
        try await forget(points.enumerated().filter { $0.offset >= Self.keptPoints || Date().timeIntervalSince($0.element.date) > Self.keptSeconds }.map(\.element))
    }

    public func previewUndo(_ point: RestorePoint) async throws -> UndoPreview {
        guard point.record.paths == nil, !point.restoresRef, let head = await currentHead(), head != point.record.head else { return UndoPreview() }
        guard let old = point.record.head else {
            return UndoPreview(head: L("Before the first commit"), leaving: Int(try await git.text(["rev-list", "--count", "HEAD"])) ?? 0)
        }
        return UndoPreview(head: try await git.text(["log", "-1", "--no-show-signature", "--format=%h %s", old]),
                           leaving: Int(try await git.text(["rev-list", "--count", "\(old)..HEAD", "--"])) ?? 0)
    }

    /// Goes back to the state, after saving the current one.
    /// - Returns: The message of the commit which was undone, to be used again.
    @discardableResult
    public func undo(_ point: RestorePoint) async throws -> String? {
        let record = point.record, state = Self.undoRefs + point.id + "/state"
        if let ref = record.ref {
            let object = Self.undoRefs + point.id + "/object"
            if ref == "stash" {
                try await saving.run(["stash", "store", "--message", record.detail, try await git.text(["rev-parse", object])])
            } else {
                // The empty old value means that it must not exist.
                try await git.run(["update-ref", ref, object, ""])
                if let upstream = record.upstream { _ = try? await git.run(["branch", "--set-upstream-to=" + upstream, record.detail]) }
            }
            try await forget([point])
            return nil
        }
        guard ongoingOperation() == nil || record.paths != nil else { throw UndoError.operationInProgress }

        var current = RestorePoint.Record(kind: record.kind, detail: record.detail, isUndo: !record.isUndo, root: root.path, hasFiles: record.hasFiles, paths: record.paths)
        current.head = nil
        func saveCurrent(untracked: [String] = [], overwritten: [String] = []) async throws {
            do { _ = try await save(current, untracked: untracked, overwritten: overwritten) }
            catch { throw error is UndoError ? error : UndoError.notSaved(error.localizedDescription) }
        }

        if let paths = record.paths {
            let tracked = Set(self.record(try await git.run(["ls-files", "-z"], readOnly: true)))
            let saved = Set(self.record(try await git.run(["ls-tree", "-r", "-z", "--name-only", "--full-tree", state], readOnly: true)))
            let untracked = paths.filter { !tracked.contains($0) && exists($0) }
            try await saveCurrent(untracked: untracked.filter { !saved.contains($0) }, overwritten: untracked.filter(saved.contains))
            let restored = paths.filter { tracked.contains($0) || saved.contains($0) }
            if !restored.isEmpty {
                try await git.run(["--literal-pathspecs", "restore", "--source=" + state, "--worktree", "--pathspec-from-file=-", "--pathspec-file-nul"],
                                  input: Data(restored.joined(separator: "\0").utf8))
            }
            for path in paths where !tracked.contains(path) && !saved.contains(path) && exists(path) && record.isUndo {
                try FileManager.default.trashItem(at: root.appendingPathComponent(path), resultingItemURL: nil)
            }
            try await forget([point])
            return nil
        }

        guard try await currentBranch() == record.branch else { throw UndoError.otherBranch(record.branch) }
        let head = await currentHead()
        let message = record.kind == .commit && !record.isUndo && head != record.head ? try await headMessage() : nil
        try await saveCurrent(overwritten: record.hasFiles ? try await untrackedFiles(overwrittenBy: state) : [])
        if record.hasFiles { try await git.run(["read-tree", "--reset", "-u", state + "^{tree}"]) }
        if head != record.head {
            // Refused if the branch has moved in this moment.
            if let old = record.head { try await git.run(["update-ref", "-m", "magic: undo", "HEAD", old, head ?? ""]) }
            else if let head { try await git.run(["update-ref", "-d", "HEAD", head]) }
        }
        if record.hasIndex { try await git.run(["read-tree", state + "^\(record.head == nil ? 1 : 2)^{tree}"]) }
        else { try await git.run(["read-tree", record.head ?? "--empty"]) }
        // Exit code 1 means that there are changes.
        try await git.run(["update-index", "-q", "--refresh"], acceptedExitCodes: [0, 1])
        try await forget([point])
        return message
    }
}
