import Foundation

public struct RebaseStep: Sendable, Identifiable, Equatable {
    public enum Action: String, Sendable, CaseIterable { case pick, squash, fixup, drop }
    public let id: ObjectID
    public let originalMessage: String
    public let isPushed: Bool
    /// Author time and address, which stay the same when the commit is picked.
    let authorKey: String
    public var action: Action = .pick
    public var message: String
    public var subject: String { String(message.prefix { $0 != "\n" }) }
}

public enum RebaseError: LocalizedError {
    case containsMerge, notAncestor, nothingLeft, squashWithoutTarget
    public var errorDescription: String? {
        switch self {
        case .containsMerge: return L("This part of the history has merge commits, which an interactive rebase would flatten. It is not supported.")
        case .notAncestor: return L("This commit is not in the history of the current branch.")
        case .nothingLeft: return L("Keep at least one commit.")
        case .squashWithoutTarget: return L("The first commit kept has no previous one to be squashed into.")
        }
    }
}

extension GitRepository {
    /// The commits from `first` to HEAD, oldest first.
    public func rebaseSteps(from first: ObjectID) async throws -> [RebaseStep] {
        do {
            try await git.run(["merge-base", "--is-ancestor", first.description, "HEAD"], readOnly: true)
        } catch let error as GitError where error.exitCode == 1 {
            throw RebaseError.notAncestor
        }
        let parents = try await git.text(["rev-list", "--parents", "-1", first.description]).split(separator: " ").dropFirst()
        guard parents.count < 2 else { throw RebaseError.containsMerge }
        let range = parents.first.map { ["\($0)..HEAD"] } ?? ["HEAD"]
        guard try await git.text(["rev-list", "--merges", "--count"] + range) == "0" else { throw RebaseError.containsMerge }

        // Without an upstream nothing counts as pushed.
        let upstream = try? await git.text(["rev-list", "@{upstream}..HEAD"])
        let unpushed = upstream.map { Set($0.split(separator: "\n").map(String.init)) }
        let fields = Parsers.fields(try await git.run(
            ["log", "-z", "--reverse", "--topo-order", "--no-show-signature", "--format=%H%x00%at %ae%x00%B"] + range, readOnly: true))
        return stride(from: 0, to: fields.count - 2, by: 3).compactMap { i in
            guard let id = ObjectID(fields[i]) else { return nil }
            let message = fields[i + 2].trimmingCharacters(in: .newlines)
            return RebaseStep(id: id, originalMessage: message, isPushed: unpushed.map { !$0.contains(fields[i]) } ?? false,
                              authorKey: fields[i + 1], message: message)
        }
    }

    /// - Parameter first: The oldest commit of the original range, whose parent is the base.
    public func rebase(_ steps: [RebaseStep], from first: ObjectID) async throws {
        let kept = steps.filter { $0.action != .drop }
        guard let leader = kept.first else { throw RebaseError.nothingLeft }
        guard leader.action == .pick else { throw RebaseError.squashWithoutTarget }

        // Has to exist until the rebase is finished, which can be after resolving conflicts and restarting the app.
        let directory = gitDirectory.appendingPathComponent("magic-rebase")
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var todo: [String] = []
        var index = 0
        while index < steps.count {
            let step = steps[index]
            index += 1
            if step.action == .drop { todo.append("drop \(step.id)"); continue }
            todo.append("pick \(step.id)")
            var messages = [step.message], changed = step.message != step.originalMessage
            while index < steps.count, steps[index].action != .pick {
                let next = steps[index]
                index += 1
                if next.action == .drop { todo.append("drop \(next.id)"); continue }
                todo.append("fixup \(next.id)")
                if next.action == .squash { messages.append(next.message); changed = true }
            }
            guard changed else { continue }
            let file = directory.appendingPathComponent(step.id.description)
            try Data(messages.joined(separator: "\n\n").utf8).write(to: file)
            // If resolving a conflict made the picked commit vanish, HEAD is another commit, whose message must not be replaced.
            todo.append("exec if [ \"$(git log -1 --no-show-signature --format='%at %ae')\" = \(Self.shellQuoted(step.authorKey)) ]; "
                        + "then git commit --quiet --amend --allow-empty --no-verify --file=\(Self.shellQuoted(file.path)); fi")
        }
        let todoFile = directory.appendingPathComponent("todo")
        try Data((todo.joined(separator: "\n") + "\n").utf8).write(to: todoFile)

        let base = try await git.text(["rev-list", "--parents", "-1", first.description]).split(separator: " ").dropFirst().first
        let runner = git.adding(["GIT_SEQUENCE_EDITOR": "cp " + Self.shellQuoted(todoFile.path)])
        try await undoable(.rebase, "") {
            try await runner.run(["rebase", "--interactive", "--no-autosquash", "--empty=keep"] + (base.map { [String($0)] } ?? ["--root"]))
        }
    }

    static func shellQuoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
