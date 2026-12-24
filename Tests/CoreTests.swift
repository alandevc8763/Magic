import Foundation
import GitCore

// Checks the core against real repositories. "CoreTests bench <repo>" measures loading a history instead.

// Git starts this program again to ask a question.
AskPassServer.answerIfAsked()

var failures = 0, passed = 0
// A lost process or continuation shall fail the run instead of blocking it.
alarm(60)
// Git refuses to clone submodules from local directories by default.
setenv("GIT_ALLOW_PROTOCOL", "file", 1)
// Never the keychain of whoever runs the tests.
setenv("GIT_CONFIG_COUNT", "1", 1); setenv("GIT_CONFIG_KEY_0", "credential.helper", 1); setenv("GIT_CONFIG_VALUE_0", "", 1)

@MainActor func check(_ condition: Bool, _ name: String, line: Int = #line) {
    if condition { passed += 1 } else { failures += 1; print("FAIL line \(line): \(name)") }
}
@MainActor func equal<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    check(a == b, "\(name): \(a) != \(b)", line: line)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "bench" {
    let repo = try await GitRepository.open(URL(fileURLWithPath: CommandLine.arguments[2]))
    for _ in 1...3 {
        let start = Date()
        var first: TimeInterval?, count = 0, lanes = 0
        for try await batch in repo.history(allBranches: true, limit: 1_000_000) {
            first = first ?? Date().timeIntervalSince(start)
            count += batch.count
            lanes = max(lanes, batch.map(\.graph.laneCount).max() ?? 0)
        }
        print(String(format: "first rows %.0f ms, %d commits in %.0f ms, max lanes %d",
                     (first ?? 0) * 1000, count, Date().timeIntervalSince(start) * 1000, lanes))
    }
    exit(0)
}

func oid(_ n: Int) -> ObjectID { ObjectID(String(format: "%040x", n))! }
let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("GitCoreTests-\(UUID().uuidString)")

func makeRepository(_ name: String) async throws -> (GitRepository, GitRunner, URL) {
    let url = temporary.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let git = GitRunner(directory: url)
    try await git.run(["init", "--quiet", "--initial-branch=main"])
    for (key, value) in [("user.name", "測試 User"), ("user.email", "t@example.com"), ("commit.gpgsign", "false"),
                         ("core.autocrlf", "false"), ("core.hooksPath", "/dev/null"), ("diff.noprefix", "true"),
                         ("color.ui", "always")] {
        try await git.run(["config", key, value])
    }
    return (try await GitRepository.open(url), git, url)
}
func write(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }

@MainActor func parsing() {
    let hex = "0123456789abcdef0123456789abcdef01234567"
    equal(ObjectID(hex)!.description, hex, "SHA-1 round trip")
    let sha256 = hex + "89abcdef0123456789abcdef"
    equal(ObjectID(sha256)!.description, sha256, "SHA-256 round trip")
    check(ObjectID("xyz") == nil && ObjectID(String(repeating: "g", count: 40)) == nil, "invalid ids")

    // Any split of the stream has to give the same commits.
    let raw = Data("\(oid(3))\0\(oid(2)) \(oid(1))\0名字\0a@b\05\0主旨 one\0\(oid(2))\0\0B\0b@b\04\0".utf8)
    for size in 1...raw.count {
        var parser = LogParser(), commits: [Commit] = []
        var offset = 0
        while offset < raw.count {
            commits += parser.append(raw.subdata(in: offset..<min(offset + size, raw.count)))
            offset += size
        }
        commits += parser.finish()
        guard commits.count == 2, commits[0].parents == [oid(2), oid(1)], commits[0].author == "名字",
              commits[0].subject == "主旨 one", commits[1].parents.isEmpty, commits[1].subject.isEmpty else {
            check(false, "log parser with chunks of \(size): \(commits)"); return
        }
    }
    passed += 1
}

@MainActor func graph() {
    var g = GraphBuilder()
    // 5 merges 4 and 3, both fork from 2.
    let merge = g.add(id: oid(5), parents: [oid(4), oid(3)])
    equal(merge.lane, 0, "merge lane")
    equal(merge.edges.map(\.kind), [.outgoing, .outgoing], "merge edges")
    equal(g.add(id: oid(4), parents: [oid(2)]).lane, 0, "first parent stays in lane")
    let side = g.add(id: oid(3), parents: [oid(2)])
    equal(side.lane, 1, "second parent lane")
    equal(side.edges.last?.lane, 0, "side branch joins the lane of the common parent")
    let base = g.add(id: oid(2), parents: [])
    equal(base.lane, 0, "base lane")
    equal(base.edges.map(\.kind), [.incoming], "root has no outgoing edge")
    equal(g.add(id: oid(1), parents: []).lane, 0, "lane is reused")

    // Every line leaving a row has to enter the next one, for arbitrary histories.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<50 {
        var builder = GraphBuilder(), open: Set<Int32> = []
        let count = 200
        for n in stride(from: count, to: 0, by: -1) {
            let parents = Set((0..<Int.random(in: 0...3, using: &random)).compactMap { _ in
                n > 1 ? Int.random(in: max(1, n - 15)..<n, using: &random) : nil })
            let row = builder.add(id: oid(n), parents: parents.map(oid))
            let entering = Set(row.edges.filter { $0.kind != .outgoing }.map(\.lane))
            if entering != open { check(false, "disconnected graph"); return }
            if row.edges.contains(where: { $0.kind == .through && Int($0.lane) == row.lane }) {
                check(false, "line drawn through a node"); return
            }
            open = Set(row.edges.filter { $0.kind != .incoming }.map(\.lane))
        }
        if !open.isEmpty { check(false, "lane without end"); return }
    }
    passed += 1
}

@MainActor func projectState() async throws {
    func summary(_ url: URL) async -> ProjectSummary? {
        if case .ready(let summary) = await ProjectState.load(url.path) { return summary }
        return nil
    }
    let (repo, git, url) = try await makeRepository("project 專案")
    let empty = await summary(url)
    check(empty?.branch != nil && empty?.head == nil && empty?.changes == 0, "project without a commit")
    for name in ["1", "2", "3"] {
        try write(name, url.appendingPathComponent(name))
        try await repo.stage([FileChange(path: name, kind: .untracked)])
        try await repo.commit(message: name, amend: false)
    }
    let remote = temporary.appendingPathComponent("project-remote.git")
    try await git.run(["clone", "--bare", ".", remote.path])
    try await git.run(["remote", "add", "origin", remote.path])
    try await git.run(["fetch", "origin"])
    let branch = try await git.text(["branch", "--show-current"])
    try await git.run(["branch", "--set-upstream-to", "origin/" + branch])
    // Two commits behind, one ahead, and two changed files.
    try await git.run(["reset", "--hard", "HEAD~2"])
    try write("own", url.appendingPathComponent("own"))
    try await repo.stage([FileChange(path: "own", kind: .untracked)])
    try await repo.commit(message: "own", amend: false)
    try write("changed", url.appendingPathComponent("1"))
    try write("new", url.appendingPathComponent("new"))
    let state = await summary(url)
    equal(state?.branch, branch, "branch of a project")
    equal([state?.changes, state?.ahead, state?.behind], [2, 1, 2], "changes, ahead and behind")
    try await git.run(["checkout", "--detach"])
    let detached = await summary(url)
    check(detached?.branch == nil && detached?.head != nil, "detached project")
    let missing = await ProjectState.load(temporary.appendingPathComponent("gone").path)
    equal(missing, .missing, "missing project")
    let plain = temporary.appendingPathComponent("no repository")
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    let unreadable = await ProjectState.load(plain.path)
    equal(unreadable, .unreadable, "folder without a repository")
}

@MainActor func updating() async throws {
    func version(_ text: String) -> AppVersion { AppVersion(text)! }
    check(version("0.10.0") > version("0.9.9") && version("v1.0") == version("1.0.0") && version("1.2") < version("1.2.1"), "order of versions")
    check(["", "v", "1.x", "1..2", "1.0-beta", "-1"].allSatisfy { AppVersion($0) == nil }, "no versions")

    let folder = temporary.appendingPathComponent("update 更新")
    func run(_ tool: String, _ arguments: [String]) async throws { try await GitRunner(directory: temporary, executable: tool).run(arguments) }
    func makeApp(_ path: String, _ version: String, id: String = "app.test", system: String = "14.0") async throws -> URL {
        let app = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Test").path)
        let info = ["CFBundleExecutable": "Test", "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try await run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return app
    }
    func installed(_ app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))?["CFBundleShortVersionString"] as? String
    }
    let app = try await makeApp("Applications/Test.app", "1.0.0")
    let feed = folder.appendingPathComponent("feed.json")
    func publish(_ archive: URL, _ version: String, digest: String? = nil) throws {
        let hash = try sha256(archive)
        let release: [String: Any] = ["tag_name": "v" + version, "html_url": "https://example.com",
                                      "assets": [["name": "Test.zip", "browser_download_url": archive.absoluteString, "digest": "sha256:" + (digest ?? hash)]]]
        try JSONSerialization.data(withJSONObject: release).write(to: feed)
    }
    func sha256(_ file: URL) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", file.path]
        process.standardOutput = pipe
        try process.run()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile().prefix(64), as: UTF8.self)
    }
    func archive(_ app: URL, _ name: String) async throws -> URL {
        let file = folder.appendingPathComponent(name + ".zip")
        try await run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, file.path])
        return file
    }
    guard let updater = AppUpdater(feed: feed, app: app) else { check(false, "updater"); return }
    func failure(_ archive: URL, _ version: String, digest: String? = nil) async throws -> UpdateError? {
        try publish(archive, version, digest: digest)
        guard let release = try await updater.newRelease() else { return nil }
        do { _ = try await updater.prepare(release); return nil } catch { return error as? UpdateError }
    }
    let good = try await archive(makeApp("new/Test.app", "1.1.0"), "good")
    for old in ["1.0.0", "0.9"] {
        try publish(good, old)
        let none = try await updater.newRelease()
        equal(none, nil, "\(old) is no update")
    }
    var error = try await failure(good, "1.1.0", digest: String(repeating: "0", count: 64))
    equal(error, .damaged, "wrong checksum")
    error = try await failure(good, "1.2.0")
    equal(error, .wrongApp, "the version is not the announced one")
    error = try await failure(archive(makeApp("other/Test.app", "1.1.0", id: "app.other"), "other"), "1.1.0")
    equal(error, .wrongApp, "another app")
    error = try await failure(archive(makeApp("future/Test.app", "1.1.0", system: "99.0"), "future"), "1.1.0")
    equal(error, .systemTooOld("99.0"), "macOS is too old")
    let changed = try await makeApp("changed/Test.app", "1.1.0")
    try write("changed", changed.appendingPathComponent("Contents/Info.plist.new"))
    error = try await failure(archive(changed, "changed"), "1.1.0")
    equal(error, .damaged, "the signature does not match")
    equal(installed(app), "1.0.0", "a rejected update changes nothing")

    try publish(good, "1.1.0")
    guard let release = try await updater.newRelease() else { check(false, "new release"); return }
    let prepared = try await updater.prepare(release)
    equal(installed(app), "1.0.0", "preparing changes nothing")
    try updater.install(prepared)
    equal(installed(app), "1.1.0", "installed")
    check(!FileManager.default.fileExists(atPath: prepared.deletingLastPathComponent().path), "the old version is removed")
    try await run("/usr/bin/codesign", ["--verify", "--strict", app.path])
}

@MainActor func everyday() async throws {
    let (repo, git, url) = try await makeRepository("everyday 日常")
    let file = url.appendingPathComponent("f")
    var ids: [ObjectID] = []
    for text in ["1", "2", "3"] {
        try write(text + "\n", file)
        try await repo.stage([FileChange(path: "f", kind: .untracked)])
        try await repo.commit(message: text, amend: false)
        ids.append(try await repo.status().head!)
    }
    func content() throws -> String { try String(contentsOf: file, encoding: .utf8) }
    let lost = try await repo.commitsLost(byResettingTo: ids[0])
    equal(lost, 2, "commits lost by a reset")
    try await repo.reset("main", to: ids[1], mode: .soft)
    var status = try await repo.status()
    equal([status.head, nil], [ids[1], nil], "soft reset moves the branch")
    equal([status.staged.count, status.unstaged.count], [1, 0], "soft reset keeps the changes staged")
    try await repo.reset("main", to: ids[0], mode: .mixed)
    status = try await repo.status()
    equal([status.staged.count, status.unstaged.count], [0, 1], "mixed reset keeps the changes")
    equal(try content(), "3\n", "mixed reset keeps the file")
    try write("untracked", url.appendingPathComponent("new"))
    try await repo.reset("main", to: ids[2], mode: .hard)
    status = try await repo.status()
    equal([status.head?.description, "\(status.changeCount)", try content()], [ids[2].description, "1", "3\n"], "hard reset, forward again")
    check(FileManager.default.fileExists(atPath: url.appendingPathComponent("new").path), "hard reset keeps untracked files")
    try await git.run(["switch", "--quiet", "--create", "other"])
    do { try await repo.reset("main", to: ids[0], mode: .hard); check(false, "reset of another branch") } catch { check(error is ResetError, "reset of another branch") }
    status = try await repo.status()
    equal(status.head, ids[2], "nothing is reset")

    // Remotes and tags
    let first = temporary.appendingPathComponent("everyday-1.git").path, second = temporary.appendingPathComponent("everyday-2.git").path
    for path in [first, second] { try await git.run(["init", "--bare", "--quiet", path]) }
    try await repo.addRemote("server", url: first)
    try await repo.push("other", to: PushTarget(remote: "server", branch: "other"), setUpstream: true, tags: false)
    try await repo.editRemote("server", newName: "公司", url: second)
    var remotes = try await repo.remotes()
    let address = try await repo.fetchURL(of: "公司")
    equal(remotes + [address], ["公司", second], "renamed and with another address")
    status = try await repo.status()
    equal(status.upstream, "公司/other", "the upstream follows the new name")
    do { try await repo.addRemote("公司", url: first); check(false, "remote exists") } catch { check(true, "remote exists") }
    try await repo.createTag("v1", at: ids[0])
    try await repo.pushTag("v1", to: "公司")
    let server = GitRunner(directory: URL(fileURLWithPath: second))
    var tags = try await server.text(["tag"])
    equal(tags, "v1", "one tag is pushed")
    try await repo.deleteTag("v1", from: "公司")
    tags = try await server.text(["tag"])
    var local = try await git.text(["tag"])
    equal([tags, local], ["", "v1"], "deleted from the remote only")
    try await repo.deleteTag("v1")
    local = try await git.text(["tag"])
    equal(local, "", "deleted")
    try await repo.removeRemote("公司")
    remotes = try await repo.remotes()
    equal(remotes, [], "remote removed")
}

@MainActor func ignoring() async throws {
    let (repo, git, url) = try await makeRepository("ignore")
    let names = ["a[1]*.log", "#odd", "!odd", "dir/sub/x.tmp", "dir/keep.txt", "end ", "back\\slash", "檔 案.txt", "a1.log"]
    try FileManager.default.createDirectory(at: url.appendingPathComponent("dir/sub"), withIntermediateDirectories: true)
    for name in names { try write("x", url.appendingPathComponent(name)) }
    func untracked() async throws -> Set<String> { Set(try await repo.status().unstaged.map(\.path)) }
    try write("# mine", url.appendingPathComponent(".gitignore"))
    let single = names.filter { !$0.hasPrefix("dir") && $0 != "a1.log" }
    try repo.ignore(single.map(IgnoreRule.file), scope: .repository)
    try repo.ignore(single.map(IgnoreRule.file), scope: .repository)
    var left = try await untracked()
    equal(left, [".gitignore", "a1.log", "dir/sub/x.tmp", "dir/keep.txt"], "exactly the chosen files are ignored")
    let text = try String(contentsOf: url.appendingPathComponent(".gitignore"), encoding: .utf8)
    check(text.hasPrefix("# mine\n/") && text.split(separator: "\n").count == single.count + 1, "rules are added once, on their own lines")
    try repo.ignore([IgnoreRule.folder(of: "dir/sub/x.tmp")!, IgnoreRule.fileExtension(of: "a1.log")!], scope: .local)
    left = try await untracked()
    equal(left, [".gitignore", "dir/keep.txt"], "a folder and an extension, only here")
    let shared = try String(contentsOf: url.appendingPathComponent(".gitignore"), encoding: .utf8)
    equal(shared, text, "the shared file is unchanged")
    check(IgnoreRule.folder(of: "x") == nil && IgnoreRule.fileExtension(of: "Makefile") == nil, "no folder, no extension")
    _ = git
}

@MainActor func fetching() async throws {
    let (repo, git, url) = try await makeRepository("fetch 擷取")
    func commit(_ name: String, in folder: URL) async throws {
        try write(name, folder.appendingPathComponent(name))
        let git = GitRunner(directory: folder)
        try await git.run(["add", "."])
        try await git.run(["-c", "user.name=Mei", "-c", "user.email=mei@example.com", "commit", "--quiet", "-m", name])
    }
    try await commit("1", in: url)
    let server = temporary.appendingPathComponent("fetch-server.git"), other = temporary.appendingPathComponent("fetch-other")
    try await git.run(["init", "--bare", "--quiet", "--initial-branch=main", server.path])
    try await git.run(["remote", "add", "origin", server.path])
    try await git.run(["push", "--quiet", "--set-upstream", "origin", "main"])
    try await git.run(["push", "--quiet", "origin", "main:old"])
    try await git.run(["branch", "mine", "main"])
    try await git.run(["branch", "--set-upstream-to=origin/old", "mine"])
    try await git.run(["tag", "local-tag"])
    var changes = try await repo.fetch(asking: false).changes
    equal(changes, [], "nothing new")

    // Somebody else pushes two commits and a branch, and deletes another one.
    try await git.run(["clone", "--quiet", server.path, other.path])
    let there = GitRunner(directory: other)
    try await commit("2", in: other)
    try await commit("3", in: other)
    try await there.run(["push", "--quiet", "origin", "main", "main:topic/新"])
    try await there.run(["push", "--quiet", "origin", "--delete", "old"])
    changes = try await repo.fetch(asking: false).changes
    equal(changes.map { "\($0.name) \($0.newCommits) \($0.isNewBranch)" }, ["origin/main 2 false", "origin/topic/新 0 true"], "new commits and a new branch")
    let names = try await repo.refs().map(\.fullName).sorted()
    equal(names, ["refs/heads/main", "refs/heads/mine", "refs/remotes/origin/main", "refs/remotes/origin/topic/新", "refs/tags/local-tag"],
          "only the remote branch is forgotten")
    let status = try await repo.status()
    equal([status.behind, status.unstaged.count, status.staged.count], [2, 0, 0], "nothing is merged")
    changes = try await repo.fetch().changes
    equal(changes, [], "reported once")

    // Going back to an older commit brings nothing new.
    try await there.run(["push", "--quiet", "--force", "origin", "HEAD~1:main"])
    changes = try await repo.fetch().changes
    equal(changes, [], "a branch set back has no new commits")

    // One remote which cannot be reached.
    try await git.run(["remote", "add", "gone", temporary.appendingPathComponent("missing.git").path])
    let missing = try await repo.fetch(asking: false)
    check(missing.failure is GitError && missing.changes.isEmpty, "missing remote")
    try await there.run(["push", "--quiet", "origin", "main"])
    changes = try await repo.fetch(asking: false).changes
    equal(changes.map { "\($0.name) \($0.newCommits)" }, ["origin/main 1"], "the other remote is still reported")
    try await git.run(["remote", "remove", "gone"])

    // All branches of a remote are new the first time.
    try await git.run(["remote", "add", "second", server.path])
    changes = try await repo.fetch().changes
    equal(changes, [], "a remote fetched for the first time is not reported")
    try await git.run(["remote", "remove", "second"])

    // A mirror is fetched into the local branches and tags, which must survive.
    try await git.run(["config", "remote.origin.fetch", "+refs/tags/*:refs/tags/*"])
    try await repo.fetch()
    let tags = try await git.text(["tag"])
    equal(tags, "local-tag", "local tags are not pruned")
}

/// Answers questions, and remembers them.
actor Answers {
    private(set) var prompts: [AskPassPrompt] = []
    private let answer: @Sendable (AskPassPrompt) async -> String?
    init(_ answer: @escaping @Sendable (AskPassPrompt) async -> String?) { self.answer = answer }
    func reply(_ prompt: AskPassPrompt) async -> String? { prompts.append(prompt); return await answer(prompt) }
}

@MainActor func asking() async throws {
    func kind(_ text: String, _ hint: String = "") -> AskPassPrompt.Kind { AskPassPrompt(text, hint: hint).kind }
    equal(kind("Username for 'https://git.example.com': "), .username(server: "https://git.example.com"), "user name")
    equal(kind("Password for 'https://mei%40example.com@git.example.com': "), .password(server: "https://git.example.com", user: "mei@example.com"), "password")
    equal(kind("Password for 'https://git.example.com/a@b': "), .password(server: "https://git.example.com/a@b", user: nil), "an @ in the path")
    equal(kind("Enter passphrase for key '/Users/o'neil/id': "), .passphrase(key: "/Users/o'neil/id"), "passphrase")
    equal(kind("git@example.com's password: "), .serverPassword(account: "git@example.com"), "password of ssh")
    equal(kind("The authenticity of host 'x' can't be established.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "), .unknownServer, "unknown server")
    equal([kind("Allow?", "confirm"), kind("Touch", "none"), kind("Code: ")], [.confirmation, .notice, .other], "others")

    let answers = Answers { if case .username = $0.kind { return "美 mei" } else { return "p'\"w\\ 密碼" } }
    let server = try AskPassServer { await answers.reply($0) }
    let (_, git, url) = try await makeRepository("ask 詢問")
    let runner = GitRunner(directory: url, environment: server.environment)
    let filled = String(decoding: try await runner.run(["credential", "fill"], input: Data("protocol=https\nhost=git.example.com\n\n".utf8)), as: UTF8.self)
    check(filled.contains("username=美 mei\n") && filled.contains("password=p'\"w\\ 密碼\n"), "answers reach git: \(filled)")
    equal(await answers.prompts.count, 2, "two questions")

    // ssh asks in the same way.
    let key = url.appendingPathComponent("key").path
    try await GitRunner(directory: url, executable: "/usr/bin/ssh-keygen").run(["-q", "-t", "ed25519", "-N", "p'\"w\\ 密碼", "-f", key])
    let publicKey = try await GitRunner(directory: url, executable: "/usr/bin/ssh-keygen", environment: server.environment).run(["-y", "-f", key])
    check(String(decoding: publicKey, as: UTF8.self).hasPrefix("ssh-ed25519 "), "passphrase of a key")

    let refusing = try AskPassServer { _ in nil }
    do {
        try await GitRunner(directory: url, environment: refusing.environment).run(["credential", "fill"], input: Data("protocol=https\nhost=x\n\n".utf8))
        check(false, "refused")
    } catch let error as GitError { check(error.needsSignIn, "refused: \(error.message)") }

    // Cancelling the command withdraws the question.
    let withdrawn = Locked2(false), asked = Locked2(false)
    let waiting = try AskPassServer { _ in
        asked.value = true
        do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { withdrawn.value = true }
        return nil
    }
    let command = Task { try await GitRunner(directory: url, environment: waiting.environment).run(["credential", "fill"], input: Data("protocol=https\nhost=x\n\n".utf8)) }
    await until { asked.value }
    command.cancel()
    _ = await command.result
    await until { withdrawn.value }
    check(asked.value && withdrawn.value, "question is withdrawn")
    _ = git
}

final class Locked2<T>: @unchecked Sendable {
    private let lock = NSLock(); private var stored: T
    init(_ value: T) { stored = value }
    var value: T { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}
@MainActor func until(_ condition: @escaping @Sendable () -> Bool) async {
    let end = Date().addingTimeInterval(10)
    while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
}

@MainActor func hanging() async throws {
    let (repo, git, url) = try await makeRepository("hang 卡住")
    try write("1", url.appendingPathComponent("1"))
    try await repo.stage([FileChange(path: "1", kind: .untracked)])
    try await repo.commit(message: "1", amend: false)
    // A server which never answers. git starts the script as it starts ssh; the script has a child of its own.
    let pidFile = url.appendingPathComponent(".git/pid").path
    let script = url.appendingPathComponent(".git/hang.sh")
    try write("#!/bin/bash\nsleep 45 &\necho $! > '\(pidFile)'\nwait\n", script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    try await git.run(["config", "core.sshCommand", "'\(script.path)'"])
    try await git.run(["config", "ssh.variant", "simple"])
    try await git.run(["config", "protocol.ssh.allow", "always"])
    try await git.run(["remote", "add", "origin", "ssh://git@example.invalid/x.git"])
    func child() -> Int32? { (try? String(contentsOfFile: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    let hung = repo.adding(["GIT_ALLOW_PROTOCOL": "file:ssh"])
    for name in ["fetch", "push", "pull"] {
        try? FileManager.default.removeItem(atPath: pidFile)
        let task = Task {
            switch name {
            case "fetch": if let failure = try await hung.fetch().failure { throw failure }
            case "push": try await hung.push("main", to: PushTarget(remote: "origin", branch: "main"), setUpstream: false, tags: false)
            default:
                try await git.run(["config", "branch.main.remote", "origin"]); try await git.run(["config", "branch.main.merge", "refs/heads/main"])
                try await hung.pull(.fastForward)
            }
        }
        await until { FileManager.default.fileExists(atPath: pidFile) && ((try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? "").hasSuffix("\n") }
        let pid = child() ?? 0
        let start = Date()
        task.cancel()
        if case .failure(let error) = await task.result { check(error is CancellationError, "\(name) cancelled: \(error)") } else { check(false, "\(name) cancelled") }
        check(Date().timeIntervalSince(start) < 2, "\(name) ends at once")
        await until { kill(pid, 0) != 0 }
        check(pid > 0 && kill(pid, 0) != 0, "\(name) leaves no process behind")
    }
    try await repo.createTag("free", at: try await repo.status().head!)

    // Nobody cancels a command in the background.
    let start = Date()
    do {
        try await GitRunner(directory: url, executable: script.path).run([], silenceLimit: 0.5)
        check(false, "silent command")
    } catch let error as GitError { check(error.message.contains("did not answer") && Date().timeIntervalSince(start) < 3, "silent command: \(error.message)") }
    let talking = url.appendingPathComponent(".git/talk.sh")
    try write("#!/bin/bash\nfor i in 1 2 3 4 5 6; do echo $i >&2; sleep 0.25; done\necho done\n", talking)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: talking.path)
    let output = try await GitRunner(directory: url, executable: talking.path).run([], silenceLimit: 1)
    equal(String(decoding: output, as: UTF8.self), "done\n", "a slow command with progress is not stopped")
}

@MainActor func deletedConflicts() async throws {
    let (repo, git, url) = try await makeRepository("deleted 刪除")
    let names = ["a [1].txt", "b.txt"]
    for name in names { try write("base\n", url.appendingPathComponent(name)) }
    try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", "base"])
    try await git.run(["switch", "--quiet", "--create", "other"])
    try write("theirs\n", url.appendingPathComponent(names[0]))
    try await git.run(["rm", "--quiet", names[1]])
    try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", "other"])
    try await git.run(["switch", "--quiet", "main"])
    try await git.run(["--literal-pathspecs", "rm", "--quiet", names[0]])
    try write("ours\n", url.appendingPathComponent(names[1]))
    try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", "main"])
    for useOurs in [true, false] {
        do { try await repo.merge("other"); check(false, "conflict") } catch {}
        let conflicts = try await repo.status().conflicts.sorted { $0.path < $1.path }
        equal(conflicts.map { [$0.isDeletedByUs, $0.isDeletedByThem] }, [[true, false], [false, true]], "who has deleted the file")
        for file in conflicts { try await repo.resolve(file, useOurs: useOurs) }
        equal(try await repo.status().conflicts, [], "resolved")
        let left = names.filter { FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path) }
        equal(left, [names[useOurs ? 1 : 0]], "only the file of the chosen side is left")
        equal(try String(contentsOf: url.appendingPathComponent(left[0]), encoding: .utf8), useOurs ? "ours\n" : "theirs\n", "content of the chosen side")
        try await repo.abort(.merge)
    }
}

/// A command which is cancelled while it holds a lock has to give it back first.
@MainActor func cancellingWithLock() async throws {
    let (_, git, url) = try await makeRepository("cancel lock")
    let linked = temporary.appendingPathComponent("cancel-linked")
    try await git.run(["commit", "--quiet", "--allow-empty", "-m", "1"])
    try await git.run(["worktree", "add", "--quiet", "-b", "linked", linked.path])
    let lock = url.appendingPathComponent(".git/test.lock").path, done = url.appendingPathComponent(".git/done").path
    for folder in [url, linked] {
        let command = "!touch '\(lock)'; sleep 0.4; rm '\(lock)'; sleep 20; touch '\(done)'"
        let task = Task { try await GitRunner(directory: folder).run(["-c", "alias.hold=" + command, "hold"]) }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: lock) { try await Task.sleep(nanoseconds: 10_000_000) }
        check(FileManager.default.fileExists(atPath: lock), "the lock is held")
        let start = Date()
        task.cancel()
        _ = await task.result
        check(!FileManager.default.fileExists(atPath: lock), "no lock is left")
        check(!FileManager.default.fileExists(atPath: done), "the command was ended")
        check(Date().timeIntervalSince(start) < 4, "ended soon")
    }
}

@MainActor func undoingResets() async throws {
    let (repo, git, url) = try await makeRepository("undo 復原")
    func put(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(text, file)
    }
    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }
    /// Everything which must be the same again.
    func state() async throws -> String {
        let head = try await git.text(["rev-parse", "--quiet", "--verify", "HEAD"], acceptedExitCodes: [0, 1])
        let branch = try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1])
        let status = String(decoding: try await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=all"]), as: UTF8.self)
        let diff = head.isEmpty ? "" : try await git.text(["diff", "--no-color", "HEAD"])
        return [head, branch, status, diff].joined(separator: "\n")
    }
    func latest() async throws -> RestorePoint {
        guard let point = try await repo.restorePoints().first else { throw CocoaError(.fileNoSuchFile) }
        return point
    }
    /// Undoes, undoes that, and undoes it again.
    func roundTrip(_ name: String, _ before: String, line: Int = #line) async throws {
        let after = try await state()
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone", line: line)
        check(try await latest().isUndo, "\(name): undoing can be undone", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), after, "\(name) done again", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone again", line: line)
        try await repo.forget(try await repo.restorePoints())
    }

    // The first commit.
    try put("a.txt", "one\n"); try put("d/b [1].txt", "b\n"); try put("gone.txt", "gone\n")
    try await repo.stage(try await repo.status().unstaged)
    var before = try await state()
    try await repo.commit(message: "first\n\nbody", amend: false)
    equal(try await repo.previewUndo(try await latest()).leaving, 1, "first commit leaves")
    equal(try await repo.undo(try await latest()), "first\n\nbody", "message to use again")
    equal(try await state(), before, "first commit undone")
    try await repo.undo(try await latest())
    try await repo.forget(try await repo.restorePoints())
    for name in ["second", "third"] {
        try put("a.txt", name + "\n"); try put(name + ".txt", name)
        try await repo.stage(try await repo.status().unstaged)
        try await repo.commit(message: name, amend: false)
    }
    try await repo.forget(try await repo.restorePoints())
    equal(try await repo.restorePoints(), [], "forgotten")

    // Staged, unstaged, deleted, removed from the index only, and untracked, all at once.
    func dirty() async throws {
        try put("a.txt", "staged\n"); try await git.run(["add", "a.txt"]); try put("a.txt", "unstaged 更\n")
        try FileManager.default.removeItem(at: url.appendingPathComponent("gone.txt"))
        try await git.run(["--literal-pathspecs", "rm", "--quiet", "--cached", "d/b [1].txt"]); try put("d/b [1].txt", "only here\n")
        try put("new.txt", "new\n"); try await git.run(["add", "new.txt"])
        try put("untracked 新.txt", "untracked\n")
    }
    let first = ObjectID(try await git.text(["rev-list", "--max-parents=0", "HEAD"]))!
    for mode in ResetMode.allCases {
        try await dirty()
        before = try await state()
        try await repo.reset("main", to: first, mode: mode)
        let preview = try await repo.previewUndo(try await latest())
        check(preview.head?.hasSuffix(" third") == true && preview.leaving == 0, "preview of \(mode): \(preview)")
        equal(try await latest().replacesFiles, mode == .hard, "\(mode) replaces files")
        try await roundTrip("reset \(mode)", before)
        try await git.run(["reset", "--quiet", "--hard"]); try await git.run(["clean", "--quiet", "--force", "-d"])
    }

    // An untracked file in the way, of the reset and of undoing it.
    let third = try await repo.status().head!
    try await repo.reset("main", to: first, mode: .hard)
    try put("third.txt", "mine, untracked\n")
    let precious = try await state()
    try await repo.reset("main", to: third, mode: .hard)
    equal(read("third.txt"), "third", "git replaces it")
    try await repo.undo(try await latest())
    equal(read("third.txt"), "mine, untracked\n", "untracked file is back")
    _ = precious
    try await repo.undo(try await repo.restorePoints().first { !$0.isUndo }!)
    equal(read("third.txt"), "third", "undoing the first reset replaces it as well")
    try await repo.undo(try await latest())
    equal(read("third.txt"), "mine, untracked\n", "and it was saved again")
    try await git.run(["reset", "--quiet", "--hard", "\(third)"])
    try await git.run(["clean", "--quiet", "--force", "-d"])
    try await repo.forget(try await repo.restorePoints())
}

@MainActor func undoingDiscards() async throws {
    let (repo, git, url) = try await makeRepository("undo discards")
    func put(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(text, file)
    }
    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }
    /// Everything which must be the same again.
    func state() async throws -> String {
        let head = try await git.text(["rev-parse", "--quiet", "--verify", "HEAD"], acceptedExitCodes: [0, 1])
        let branch = try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1])
        let status = String(decoding: try await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=all"]), as: UTF8.self)
        let diff = head.isEmpty ? "" : try await git.text(["diff", "--no-color", "HEAD"])
        return [head, branch, status, diff].joined(separator: "\n")
    }
    func latest() async throws -> RestorePoint {
        guard let point = try await repo.restorePoints().first else { throw CocoaError(.fileNoSuchFile) }
        return point
    }
    /// Undoes, undoes that, and undoes it again.
    func roundTrip(_ name: String, _ before: String, line: Int = #line) async throws {
        let after = try await state()
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone", line: line)
        check(try await latest().isUndo, "\(name): undoing can be undone", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), after, "\(name) done again", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone again", line: line)
        try await repo.forget(try await repo.restorePoints())
    }

    for name in ["first", "second", "third"] {
        try put("a.txt", name + "\n"); try put(name + ".txt", name)
        if name == "first" { try put("d/b [1].txt", "b\n"); try put("gone.txt", "gone\n") }
        try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", name])
    }
    // Staged, unstaged, deleted, removed from the index only, and untracked, all at once.
    func dirty() async throws {
        try put("a.txt", "staged\n"); try await git.run(["add", "a.txt"]); try put("a.txt", "unstaged 更\n")
        try FileManager.default.removeItem(at: url.appendingPathComponent("gone.txt"))
        try await git.run(["--literal-pathspecs", "rm", "--quiet", "--cached", "d/b [1].txt"]); try put("d/b [1].txt", "only here\n")
        try put("new.txt", "new\n"); try await git.run(["add", "new.txt"])
        try put("untracked 新.txt", "untracked\n")
    }
    var before = ""
    // Discarding restores only the files discarded.
    try await dirty()
    try put("other.txt", "x"); try await git.run(["add", "other.txt"]); try put("other.txt", "y")
    before = try await state()
    let discarded = try await repo.status().unstaged.filter { ["a.txt", "gone.txt", "untracked 新.txt", "d/b [1].txt"].contains($0.path) }
    equal(discarded.count, 4, "files to discard")
    try await repo.discard(discarded)
    equal([read("a.txt"), read("gone.txt"), read("untracked 新.txt"), read("d/b [1].txt")], ["staged\n", "gone\n", nil, nil], "discarded")
    equal(try await latest().fileCount, 4, "four files")
    try await roundTrip("discard", before)
    try await repo.discard(discarded)
    try put("other.txt", "z")
    try await repo.undo(try await latest())
    equal([read("a.txt"), read("other.txt")], ["unstaged 更\n", "z"], "other files are left alone")
    // A part of a file.
    let file = try await repo.status().unstaged.first { $0.path == "a.txt" }!
    let part = try await repo.diff(of: file, staged: false)
    before = try await state()
    try await repo.discard(part.patch(selecting: part.changedLines, reverse: true)!, in: file)
    equal(read("a.txt"), "staged\n", "lines discarded")
    try await roundTrip("discard lines", before)
    try await git.run(["reset", "--quiet", "--hard"]); try await git.run(["clean", "--quiet", "--force", "-d"])
}

@MainActor func undoingCommits() async throws {
    let (repo, git, url) = try await makeRepository("undo commits")
    func put(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(text, file)
    }
    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }
    /// Everything which must be the same again.
    func state() async throws -> String {
        let head = try await git.text(["rev-parse", "--quiet", "--verify", "HEAD"], acceptedExitCodes: [0, 1])
        let branch = try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1])
        let status = String(decoding: try await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=all"]), as: UTF8.self)
        let diff = head.isEmpty ? "" : try await git.text(["diff", "--no-color", "HEAD"])
        return [head, branch, status, diff].joined(separator: "\n")
    }
    func latest() async throws -> RestorePoint {
        guard let point = try await repo.restorePoints().first else { throw CocoaError(.fileNoSuchFile) }
        return point
    }
    /// Undoes, undoes that, and undoes it again.
    func roundTrip(_ name: String, _ before: String, line: Int = #line) async throws {
        let after = try await state()
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone", line: line)
        check(try await latest().isUndo, "\(name): undoing can be undone", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), after, "\(name) done again", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone again", line: line)
        try await repo.forget(try await repo.restorePoints())
    }

    for name in ["first", "second", "third"] {
        try put("a.txt", name + "\n"); try put(name + ".txt", name)
        if name == "first" { try put("d/b [1].txt", "b\n"); try put("gone.txt", "gone\n") }
        try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", name])
    }
    let third = try await repo.status().head!
    var before = ""
    // Commands which create commits, with an uncommitted change elsewhere.
    try await git.run(["switch", "--quiet", "--create", "topic", "HEAD~1"])
    try put("topic.txt", "topic\n"); try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", "topic"])
    let topic = try await repo.status().head!
    try put("gone.txt", "uncommitted\n")
    before = try await state()
    try await repo.merge("main"); try await roundTrip("merge", before)
    try await repo.cherryPick(third); try await roundTrip("cherry-pick", before)
    try await repo.revert(topic); try await roundTrip("revert", before)
    try await repo.commit(message: "amended", amend: true); try await roundTrip("amend", before)
    try await git.run(["restore", "gone.txt"])
    before = try await state()
    try await repo.rebase(onto: "main"); try await roundTrip("rebase", before)
    var steps = try await repo.rebaseSteps(from: topic)
    steps[0].message = "reworded"
    try await repo.rebase(steps, from: topic); try await roundTrip("interactive rebase", before)

    // Nothing happened, nothing to undo.
    try await repo.merge("topic")
    do { try await repo.merge("missing"); check(false, "missing branch") } catch {}
    equal(try await repo.restorePoints(), [], "no change is not listed")

    // Undoing a rebase which has stopped has to wait, afterwards it works.
    try put("a.txt", "conflict\n"); try await git.run(["commit", "--quiet", "-am", "conflict"])
    before = try await state()
    do { try await repo.rebase(onto: "main"); check(false, "conflict") } catch {}
    do { try await repo.undo(try await latest()); check(false, "in progress") } catch { check(error is UndoError, "in progress") }
    try await repo.resolve(try await repo.status().conflicts[0], useOurs: false)
    try await repo.resume(.rebase)
    try await roundTrip("rebase with a conflict", before)

    // On another branch it would move the wrong one.
    try put("x", "x"); try await git.run(["add", "x"]); try await repo.commit(message: "x", amend: false)
    try await git.run(["switch", "--quiet", "main"])
    before = try await state()
    do { try await repo.undo(try await latest()); check(false, "other branch") } catch { check(error is UndoError, "other branch") }
    equal(try await state(), before, "nothing changed")
    try await repo.forget(try await repo.restorePoints())
}

@MainActor func undoingDeletions() async throws {
    let (repo, git, url) = try await makeRepository("undo refs")
    func put(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(text, file)
    }
    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }
    /// Everything which must be the same again.
    func state() async throws -> String {
        let head = try await git.text(["rev-parse", "--quiet", "--verify", "HEAD"], acceptedExitCodes: [0, 1])
        let branch = try await git.text(["symbolic-ref", "--quiet", "HEAD"], acceptedExitCodes: [0, 1])
        let status = String(decoding: try await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=all"]), as: UTF8.self)
        let diff = head.isEmpty ? "" : try await git.text(["diff", "--no-color", "HEAD"])
        return [head, branch, status, diff].joined(separator: "\n")
    }
    func latest() async throws -> RestorePoint {
        guard let point = try await repo.restorePoints().first else { throw CocoaError(.fileNoSuchFile) }
        return point
    }
    /// Undoes, undoes that, and undoes it again.
    func roundTrip(_ name: String, _ before: String, line: Int = #line) async throws {
        let after = try await state()
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone", line: line)
        check(try await latest().isUndo, "\(name): undoing can be undone", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), after, "\(name) done again", line: line)
        try await repo.undo(try await latest())
        equal(try await state(), before, "\(name) undone again", line: line)
        try await repo.forget(try await repo.restorePoints())
    }

    for name in ["first", "second", "third"] {
        try put("a.txt", name + "\n"); try put(name + ".txt", name)
        if name == "first" { try put("d/b [1].txt", "b\n"); try put("gone.txt", "gone\n") }
        try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", name])
    }
    // Deleted refs.
    let head = try await git.text(["rev-parse", "HEAD"])
    try await git.run(["branch", "--track", "merged", "main"])
    try await repo.deleteBranch("merged")
    try await repo.undo(try await latest())
    equal(try await git.text(["for-each-ref", "--format=%(objectname) %(upstream:short)", "refs/heads/merged"]), head + " main", "branch and its upstream")
    try await git.run(["tag", "-a", "-m", "annotated", "v 1".replacingOccurrences(of: " ", with: "")])
    let tag = try await git.text(["rev-parse", "refs/tags/v1"])
    try await repo.deleteTag("v1")
    try await repo.undo(try await latest())
    equal(try await git.text(["rev-parse", "refs/tags/v1"]), tag, "annotated tag")
    try put("a.txt", "stashed\n"); try await repo.stashPush(message: "a 'stash' 更")
    let stash = try await repo.stashes()[0]
    try await repo.stashDrop(stash)
    try await git.run(["gc", "--quiet", "--prune=now"])
    try await repo.undo(try await latest())
    equal(try await repo.stashes().map(\.target), [stash.target], "stash")
    equal(try await repo.stashes()[0].message, stash.message, "message of the stash")
    equal(try await repo.restorePoints(), [], "nothing left to undo")

    // Linked worktrees have their own list, and survive gc in another one.
    let linked = temporary.appendingPathComponent("undo-linked")
    try await git.run(["worktree", "add", "--quiet", "-b", "linked", linked.path])
    let other = try await GitRepository.open(linked)
    try write("precious\n", linked.appendingPathComponent("a.txt"))
    try await other.discard(try await other.status().unstaged)
    equal(try await repo.restorePoints(), [], "separate lists")
    try await git.run(["gc", "--quiet", "--prune=now"])
    try await other.undo(try await other.restorePoints()[0])
    equal(try String(contentsOf: linked.appendingPathComponent("a.txt"), encoding: .utf8), "precious\n", "undone in a worktree")

    // If the state cannot be saved, nothing is discarded.
    try put("a.txt", "keep me\n")
    try await git.run(["config", "filter.broken.clean", "false"]); try await git.run(["config", "filter.broken.required", "true"])
    try write("a.txt filter=broken\n", url.appendingPathComponent(".git/info/attributes"))
    do { try await repo.discard([FileChange(path: "a.txt", kind: .modified)]); check(false, "not saved") } catch { check(error is UndoError, "not saved: \(error)") }
    equal(read("a.txt"), "keep me\n", "not discarded")
    try FileManager.default.removeItem(at: url.appendingPathComponent(".git/info/attributes"))

    // The list does not grow forever.
    try put("a.txt", "1\n"); try await repo.discard([FileChange(path: "a.txt", kind: .modified)])
    let commit = try await git.text(["rev-parse", "refs/magic/undo/\(try await latest().id)/state"])
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let copies = (1...60).map { "create refs/magic/undo/\(now - $0 * 1000)-aaaa/state \(commit)" } + ["create refs/magic/undo/\(now - 40 * 86_400_000)-bbbb/state \(commit)"]
    try await git.run(["update-ref", "--stdin"], input: Data((copies.joined(separator: "\n") + "\n").utf8))
    try put("a.txt", "2\n")
    let start = Date()
    try await repo.discard([FileChange(path: "a.txt", kind: .modified)])
    if ProcessInfo.processInfo.environment["TIMES"] != nil { print("discard with backup: \(Int(Date().timeIntervalSince(start) * 1000)) ms") }
    equal(try await repo.restorePoints().count, 50, "fifty are kept")
    try await git.run(["update-ref", "--stdin"], input: Data((try await repo.restorePoints().map { "delete refs/magic/undo/\($0.id)/state" }.joined(separator: "\n") + "\n" + copies.last! + "\n").utf8))
    try put("a.txt", "3\n"); try await repo.discard([FileChange(path: "a.txt", kind: .modified)])
    equal(try await repo.restorePoints().count, 1, "older than a month")
}

@MainActor func diffLayout() async throws {
    func parts(_ a: String, _ b: String) -> [String] {
        let changes = LineChanges.between(a, b)
        func cut(_ text: String, _ ranges: [Range<Int>]) -> [String] { ranges.map { (text as NSString).substring(with: NSRange($0)) } }
        return cut(a, changes.old) + ["|"] + cut(b, changes.new)
    }
    equal(parts("let a = foo(1, 2)", "let a = bar(1, 3)"), ["foo", "2", "|", "bar", "3"], "words")
    equal(parts("今天天氣很好😀 ok", "今天天氣不好😀 ok"), ["很", "|", "不"], "Chinese, and offsets in UTF-16")
    equal(parts("😀 aa bb", "😀 aa cc"), ["bb", "|", "cc"], "after an emoji")
    equal(parts("completely different", "nothing in common here"), ["|"], "too different")
    equal(parts("same", "same"), ["|"], "same")
    equal(parts("    x = 1", "  x = 1"), ["    ", "|", "  "], "indentation")

    let text = "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,5 +1,5 @@\n a\n-b\n-c\n+B\n d\n+e\n-z\n\\ No newline at end of file\n+z2\n\\ No newline at end of file\n"
    let pairs = FileDiff(Data(text.utf8)).hunks[0].pairs
    equal(pairs, [LinePair(old: 0, new: 0), LinePair(old: 1, new: 3), LinePair(old: 2, new: nil), LinePair(old: 4, new: 4), LinePair(old: nil, new: 5),
                  LinePair(old: 6, new: 8), LinePair(old: 7, new: 9)], "side by side")

    let (repo, git, url) = try await makeRepository("layout 圖片")
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3]), png2 = Data([0x89, 0x50, 0x4E, 0x47, 0, 9, 9])
    try write("a\nb  c\n", url.appendingPathComponent("s.txt")); try png.write(to: url.appendingPathComponent("p 圖.png"))
    try await git.run(["add", "."]); try await git.run(["commit", "--quiet", "-m", "1"])
    let root = try await repo.status().head!
    try write("  a\nb c\nnew\n", url.appendingPathComponent("s.txt")); try png2.write(to: url.appendingPathComponent("p 圖.png"))
    let file = FileChange(path: "s.txt", kind: .modified), picture = FileChange(path: "p 圖.png", kind: .modified)
    equal(try await repo.diff(of: file, staged: false).changedLines.count, 5, "with white space")
    let quiet = try await repo.diff(of: file, staged: false, ignoringSpace: true)
    equal(quiet.changedLines.count, 1, "without white space")
    check(quiet.patch(selecting: quiet.changedLines, reverse: false) == nil, "no patch from it")
    equal(try await repo.diff(of: picture, staged: false).images, FileImages(old: png, new: png2), "unstaged picture")
    try await repo.stage([picture])
    try Data([0, 1]).write(to: url.appendingPathComponent("p 圖.png"))
    equal(try await repo.diff(of: picture, staged: true).images, FileImages(old: png, new: png2), "staged picture")
    try await git.run(["commit", "--quiet", "-m", "2"])
    let head = try await repo.status().head!
    equal(try await repo.diff(of: picture, in: head).images, FileImages(old: png, new: png2), "committed picture")
    equal(try await repo.diff(of: FileChange(path: "p 圖.png", kind: .added), in: root).images, FileImages(old: nil, new: png), "first commit")
    try png.write(to: url.appendingPathComponent("n.png"))
    equal(try await repo.diff(of: FileChange(path: "n.png", kind: .untracked), staged: false).images, FileImages(old: nil, new: png), "untracked picture")
}

@MainActor func pulling() async throws {
    let (repo, git, url) = try await makeRepository("pull 拉取")
    func commit(_ name: String, _ git: GitRunner) async throws {
        try write(name, git.directory.appendingPathComponent(name))
        try await git.run(["add", "."])
        try await git.run(["-c", "user.name=Mei", "-c", "user.email=mei@example.com", "commit", "--quiet", "-m", name])
    }
    do { try await repo.pull(.merge); check(false, "no upstream") } catch let error as GitError { check(!error.message.isEmpty, "no upstream is explained") }
    try await commit("1", git)
    let server = temporary.appendingPathComponent("pull-server.git"), other = temporary.appendingPathComponent("pull-other")
    try await git.run(["clone", "--quiet", "--bare", url.path, server.path])
    try await git.run(["remote", "add", "origin", server.path])
    try await git.run(["push", "--quiet", "--set-upstream", "origin", "main"])
    try await git.run(["clone", "--quiet", server.path, other.path])
    let there = GitRunner(directory: other)
    func subjects() async throws -> [String] { try await git.text(["log", "--no-merges", "--topo-order", "--format=%s"]).split(separator: "\n").map(String.init).sorted() }
    func merges() async throws -> String { try await git.text(["rev-list", "--count", "--merges", "HEAD"]) }

    try await commit("2", there); try await there.run(["push", "--quiet"])
    try await repo.pull(.fastForward)
    equal(try await subjects(), ["1", "2"], "fast-forward")
    try await commit("mine", git); try await commit("3", there); try await there.run(["push", "--quiet"])
    do { try await repo.pull(.fastForward); check(false, "diverged") } catch { check(error is GitError, "diverged branches are refused") }
    try await repo.pull(.rebase)
    equal(try await subjects() + [try await merges()], ["1", "2", "3", "mine", "0"], "rebase")
    try await commit("4", there); try await there.run(["push", "--quiet"])
    try await repo.pull(.merge)
    equal(try await subjects() + [try await merges()], ["1", "2", "3", "4", "mine", "1"], "merge")
}

@MainActor func pushing() async throws {
    equal(PushTarget(upstream: "a/b/c", remotes: ["a", "a/b"]), PushTarget(remote: "a/b", branch: "c"), "remote with a slash")
    let (repo, git, url) = try await makeRepository("push 推送")
    func commit(_ name: String) async throws {
        try write(name, url.appendingPathComponent(name))
        try await repo.stage([FileChange(path: name, kind: .untracked)])
        try await repo.commit(message: name, amend: false)
    }
    try await commit("1")
    let none = try await repo.defaultPushTarget(of: "main", upstream: nil, remotes: [])
    equal(none, nil, "no remote")
    for name in ["backup", "origin"] {
        let path = temporary.appendingPathComponent("push-\(name).git").path
        try await git.run(["init", "--bare", "--quiet", path])
        try await git.run(["remote", "add", name, path])
    }
    func remote(_ name: String, _ ref: String) async throws -> String {
        try await GitRunner(directory: temporary.appendingPathComponent("push-\(name).git")).text(["rev-parse", "--verify", "--quiet", ref], acceptedExitCodes: [0, 1])
    }
    let remotes = try await repo.remotes()
    let first = try await repo.defaultPushTarget(of: "main", upstream: nil, remotes: remotes)
    equal(first, PushTarget(remote: "origin", branch: "main"), "origin is preferred")
    var comparison = try await repo.comparePush(of: "main", to: PushTarget(remote: "origin", branch: "main"))
    equal(comparison, PushComparison(ahead: 1, behind: 0, isNewBranch: true), "new remote branch")
    try await repo.push("main", to: PushTarget(remote: "origin", branch: "main"), setUpstream: true, tags: false)
    var status = try await repo.status()
    equal(status.upstream, "origin/main", "upstream is set")

    try await commit("2")
    try await repo.createTag("v1", at: try await repo.status().head!)
    let other = PushTarget(remote: "backup", branch: "review/主 線")
    let valid = PushTarget(remote: "backup", branch: "review/主線")
    do { try await repo.push("main", to: other, setUpstream: false, tags: false); check(false, "invalid name") } catch { check(true, "invalid name") }
    try await repo.push("main", to: valid, setUpstream: false, tags: true)
    status = try await repo.status()
    equal([status.upstream, "\(status.ahead)"], ["origin/main", "1"], "another remote leaves upstream alone")
    let head = try await git.text(["rev-parse", "HEAD"])
    let pushed = try await remote("backup", "refs/heads/review/主線"), tag = try await remote("backup", "refs/tags/v1")
    equal([pushed, tag], [head, head], "pushed with another name and with tags")
    let untouched = try await remote("origin", "refs/tags/v1")
    equal(untouched, "", "nothing else is pushed")
    try await git.run(["config", "branch.main.pushRemote", "backup"])
    let configured = try await repo.defaultPushTarget(of: "main", upstream: "origin/main", remotes: remotes)
    equal(configured, PushTarget(remote: "backup", branch: "main"), "configured push remote")

    try await git.run(["reset", "--hard", "HEAD~1"])
    try await commit("3")
    comparison = try await repo.comparePush(of: "main", to: valid)
    equal([comparison.ahead, comparison.behind], [1, 1], "diverged")
    equal(comparison.remoteHead?.description, head, "remote commit compared with")
    check(comparison.replaced.count == 1 && comparison.replaced[0].contains(" 2 ("), "commits a force push would remove")
    do { try await repo.push("main", to: valid, setUpstream: false, tags: false); check(false, "never forced") } catch { check(true, "never forced") }
    let kept = try await remote("backup", "refs/heads/review/主線")
    equal(kept, head, "remote commits are kept")

    // Somebody pushes, and a fetch in the background notices it, after the user has seen the comparison.
    let other2 = temporary.appendingPathComponent("push-other")
    try await git.run(["clone", "--quiet", "--branch", valid.branch, temporary.appendingPathComponent("push-backup.git").path, other2.path])
    let colleague = GitRunner(directory: other2)
    try await colleague.run(["-c", "user.name=C", "-c", "user.email=c@example.com", "commit", "--quiet", "--allow-empty", "-m", "colleague"])
    try await colleague.run(["push", "--quiet"])
    try await repo.fetch("backup")
    let theirs = try await remote("backup", "refs/heads/review/主線")
    do {
        try await repo.push("main", to: valid, setUpstream: false, tags: false, replacing: comparison.remoteHead)
        check(false, "commits not seen are not replaced")
    } catch { check(true, "commits not seen are not replaced") }
    let survived = try await remote("backup", "refs/heads/review/主線")
    equal(survived, theirs, "the commit of the colleague is kept")
    comparison = try await repo.comparePush(of: "main", to: valid)
    equal(comparison.behind, 2, "both commits are shown now")
    try await repo.push("main", to: valid, setUpstream: false, tags: false, replacing: comparison.remoteHead)
    let forced = try await remote("backup", "refs/heads/review/主線"), own = try await git.text(["rev-parse", "HEAD"])
    equal(forced, own, "force push")
    try await git.run(["remote", "set-url", "origin", "https://me:secret@example.com/a.git"])
    let address = try await repo.pushURL(of: "origin")
    equal(address, "https://me@example.com/a.git", "password is not shown")
}

@MainActor func workflow() async throws {
    let (repo, git, url) = try await makeRepository("空 格 repo")
    equal(try await repo.status().changeCount, 0, "empty status")
    var empty = 0
    for try await batch in repo.history(allBranches: true, limit: 10) { empty += batch.count }
    equal(empty, 0, "history of an empty repository")

    try write("one\n", url.appendingPathComponent("a 檔.txt"))
    try write("x\n", url.appendingPathComponent("[b].txt"))
    try write("y\n", url.appendingPathComponent("b.txt"))
    var status = try await repo.status()
    equal(status.unstaged.map(\.kind), [.untracked, .untracked, .untracked], "untracked")
    try await repo.stage(status.unstaged.filter { $0.path == "[b].txt" })
    equal(try await repo.status().staged.map(\.path), ["[b].txt"], "a path is not a pattern")
    try await repo.unstage(try await repo.status().staged)
    equal(try await repo.status().staged.count, 0, "unstage before the first commit")
    try await repo.stage(status.unstaged)
    try await repo.commit(message: "第一\n\n# 內文 kept\n", amend: false)
    equal(try await repo.headMessage(), "第一\n\n# 內文 kept", "message is kept verbatim")

    try await git.run(["mv", "b.txt", "c.txt"])
    status = try await repo.status()
    equal(status.staged, [FileChange(path: "c.txt", originalPath: "b.txt", kind: .renamed)], "rename")
    check(try await repo.diff(of: status.staged[0], staged: true).header.contains("rename from b.txt"), "rename diff")
    try await repo.unstage(status.staged)
    equal(try await repo.status().staged.count, 0, "both sides of a rename are unstaged")
    try await repo.stage(try await repo.status().unstaged)
    try await repo.commit(message: "rename", amend: false)
    let head = try await repo.status().head!
    let details = try await repo.details(of: head)
    equal(details.files, [FileChange(path: "c.txt", originalPath: "b.txt", kind: .renamed)], "files of a commit")
    equal(details.message.trimmingCharacters(in: .newlines), "rename", "message of a commit")

    try await repo.createBranch("feature/甲", at: nil)
    try write("two\n", url.appendingPathComponent("a 檔.txt"))
    try await repo.stage(try await repo.status().unstaged)
    try await repo.commit(message: "feature", amend: false)
    try await git.run(["tag", "-a", "v1", "-m", "tag"])
    try await repo.switchTo(branch: "main")
    try write("three\n", url.appendingPathComponent("a 檔.txt"))
    try await repo.stage(try await repo.status().unstaged)
    try await repo.commit(message: "main", amend: false)
    let refs = try await repo.refs()
    equal(refs.first { $0.kind == .tag }?.target, refs.first { $0.name == "feature/甲" }?.target, "annotated tag is peeled")
    equal(refs.first { $0.isHead }?.name, "main", "current branch")

    do { try await repo.merge("feature/甲"); check(false, "merge has to conflict") } catch is GitError { passed += 1 }
    equal(repo.ongoingOperation(), .merge, "merge in progress")
    let conflicts = try await repo.status().conflicts
    equal(conflicts.map(\.path), ["a 檔.txt"], "conflict")
    try await repo.resolve(conflicts[0], useOurs: false)
    try await repo.resume(.merge)
    equal(repo.ongoingOperation(), nil, "merge finished")
    equal(try String(contentsOf: url.appendingPathComponent("a 檔.txt")), "two\n", "their side is used")
    var rows: [HistoryRow] = []
    for try await batch in repo.history(allBranches: false, limit: 100) { rows += batch }
    equal(rows.count, 5, "history")
    equal(rows[0].commit.parents.count, 2, "merge commit")

    try write("work\n", url.appendingPathComponent("a 檔.txt"))
    try await repo.stashPush(message: "wip 暫存")
    let stashes = try await repo.stashes()
    check(stashes.count == 1 && stashes[0].message.contains("wip 暫存"), "stash list")
    try await repo.stashPop(stashes[0])
    equal(try await repo.status().unstaged.count, 1, "stash pop")
    try await repo.discard(try await repo.status().unstaged)
    equal(try await repo.status().changeCount, 0, "discard")
}

/// Stages and unstages random selections and compares the index with the content expected from the selection.
@MainActor func partialStaging(_ name: String, old: String?, new: String?, encoding: String.Encoding = .utf8) async throws {
    let (repo, git, url) = try await makeRepository(name)
    let path = "f 檔.txt", file = url.appendingPathComponent(path)
    try write("k\n", url.appendingPathComponent("keep"))
    if let old { try old.data(using: encoding)!.write(to: file) }
    try await git.run(["add", "-A"])
    try await git.run(["commit", "--quiet", "-m", "base"])
    if let new { try new.data(using: encoding)!.write(to: file) } else { try FileManager.default.removeItem(at: file) }

    for reverse in [false, true] {
        for round in 0..<8 {
            try await git.run(reverse ? ["add", "-A"] : ["reset", "--quiet"])
            let status = try await repo.status()
            guard let change = (reverse ? status.staged : status.unstaged).first else { check(false, "\(name): no change"); return }
            let diff = try await repo.diff(of: change, staged: reverse)
            let all = diff.changedLines
            let selection = round == 0 ? all : all.filter { _ in Bool.random() }
            guard let patch = diff.patch(selecting: selection, reverse: reverse) else { continue }
            // Applied lines are taken from the new side, all others from the old one.
            var expected: [String] = []
            for (h, hunk) in diff.hunks.enumerated() {
                for (l, line) in hunk.lines.enumerated() {
                    let applied = selection.contains(LineRef(hunk: h, line: l)) != reverse
                    if line.kind == .context || (line.kind == .added && applied) || (line.kind == .removed && !applied) {
                        expected.append(line.text)
                    }
                }
            }
            do { try await repo.applyToIndex(patch, reverse: reverse) } catch {
                check(false, "\(name) reverse=\(reverse): \(error.localizedDescription)\n\(String(decoding: patch, as: UTF8.self))"); return
            }
            let entry = try await git.run(["ls-files", "--", path])
            let data = entry.isEmpty ? Data() : try await git.run(["show", ":" + path])
            var actual = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(data: $0, encoding: encoding)! }
            if actual.last == "" { actual.removeLast() }
            // The diff only has the changed regions, so compare the lines which can be affected.
            let ids = Set(diff.hunks.flatMap { $0.lines.map(\.text) })
            // Latin-1 content is shown byte for byte, exactly as decoded here.
            equal(actual.filter(ids.contains), expected, "\(name) reverse=\(reverse) round \(round)")
        }
    }
}

/// Discards random lines and compares the file with the lines which have to be left.
@MainActor func partialDiscarding(_ name: String, old: String?, new: String?, encoding: String.Encoding = .utf8) async throws {
    let (repo, git, url) = try await makeRepository("discard " + name)
    let path = "f 檔.txt", file = url.appendingPathComponent(path)
    try write("k\n", url.appendingPathComponent("keep"))
    if let old { try old.data(using: encoding)!.write(to: file) }
    try await git.run(["add", "-A"])
    try await git.run(["commit", "--quiet", "-m", "base"])
    for round in 0..<8 {
        if let new { try new.data(using: encoding)!.write(to: file) } else { try? FileManager.default.removeItem(at: file) }
        guard let change = try await repo.status().unstaged.first else { check(false, "\(name): no change"); return }
        let diff = try await repo.diff(of: change, staged: false)
        let all = diff.changedLines
        let selection = round == 0 ? all : all.filter { _ in Bool.random() }
        guard let patch = diff.patch(selecting: selection, reverse: true) else { continue }
        var expected: [String] = []
        for (h, hunk) in diff.hunks.enumerated() {
            for (l, line) in hunk.lines.enumerated() {
                let discarded = selection.contains(LineRef(hunk: h, line: l))
                if line.kind == .context || (line.kind == .added && !discarded) || (line.kind == .removed && discarded) { expected.append(line.text) }
            }
        }
        do { try await repo.discard(patch, in: FileChange(path: file.lastPathComponent, kind: old == nil ? .untracked : new == nil ? .deleted : .modified)) } catch { check(false, "discard \(name): \(error.localizedDescription)"); return }
        let data = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        var actual = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(data: $0, encoding: encoding)! }
        if actual.last == "" { actual.removeLast() }
        let ids = Set(diff.hunks.flatMap { $0.lines.map(\.text) })
        equal(actual.filter(ids.contains), expected, "discard \(name) round \(round)")
        let staged = try await repo.status().staged.count
        equal(staged, 0, "discarding leaves the index alone")
    }
}

@MainActor func inspection() async throws {
    let (repo, git, url) = try await makeRepository("inspect")
    let old = url.appendingPathComponent("舊 名.txt")
    try write("a\nb\nc\nd\ne\n", old)
    try await git.run(["add", "-A"]); try await repo.commit(message: "create", amend: false)
    try await git.run(["mv", "舊 名.txt", "new \"q\".txt"]); try await repo.commit(message: "rename", amend: false)
    let new = url.appendingPathComponent("new \"q\".txt")
    try write("a\nB\nc\nd\ne\n", new)
    try await git.run(["add", "-A"]); try await repo.commit(message: "edit", amend: false)
    try write("other\n", url.appendingPathComponent("other")); try await git.run(["add", "-A"]); try await repo.commit(message: "other", amend: false)

    let history = try await repo.fileHistory("new \"q\".txt")
    equal(history.map(\.commit.subject), ["edit", "rename", "create"], "file history follows renames")
    equal(history.map(\.change.path), ["new \"q\".txt", "new \"q\".txt", "舊 名.txt"], "name in each commit")
    equal(history.map(\.change.kind), [.modified, .renamed, .added], "kind of each change")
    equal(try await repo.diff(of: history[2].change, in: history[2].id).changedLines.count, 5, "diff under the old name")

    try write("a\nB\nc\nd\ne\nf\n", new)
    let blame = try await repo.blame("new \"q\".txt", at: nil)
    equal(blame.lines.map(\.text), ["a", "B", "c", "d", "e", "f"], "blame text")
    equal(blame.lines.map { blame.commits[$0.commit].summary }.prefix(3), ["create", "edit", "create"], "blame commits")
    check(blame.commits[blame.lines[5].commit].isUncommitted, "uncommitted line")
    let edit = blame.commits[blame.lines[1].commit]
    equal(edit.previousPath, "new \"q\".txt", "path before the commit")
    let earlier = try await repo.blame(edit.previousPath!, at: edit.previous)
    equal(earlier.lines[1].text, "b", "blame before the commit")
    equal(try await repo.trackedFiles().sorted(), ["new \"q\".txt", "other"], "tracked files")
}

@MainActor func interactiveRebase() async throws {
    let (repo, git, url) = try await makeRepository("it's a rebase")
    for name in ["a", "b", "c", "d", "e"] {
        try write(name + "\n", url.appendingPathComponent(name))
        try await git.run(["add", "-A"])
        try await git.run(["commit", "--quiet", "-m", name, "--date=2020-01-0\(name.utf8.first! - 96)T00:00:00Z"])
    }
    func log() async throws -> [String] {
        try await git.text(["log", "--reverse", "--format=%B%x00"]).components(separatedBy: "\0")
            .map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }
    func ids() async throws -> [ObjectID] {
        try await git.text(["rev-list", "--reverse", "HEAD"]).split(separator: "\n").map { ObjectID(String($0))! }
    }
    var commits = try await ids()
    var steps = try await repo.rebaseSteps(from: commits[1])
    equal(steps.map(\.subject), ["b", "c", "d", "e"], "steps, oldest first")
    check(steps.allSatisfy { !$0.isPushed }, "nothing is pushed without upstream")
    // e, b+c with a new message, d dropped.
    steps[0].message = "b 'quoted' $HOME `x`\n\n# body"
    steps[1].action = .squash
    steps[2].action = .drop
    steps = [steps[3], steps[0], steps[1], steps[2]]
    try await repo.rebase(steps, from: commits[1])
    equal(try await log(), ["a", "e", "b 'quoted' $HOME `x`\n\n# body\n\nc"], "reorder, reword, squash and drop")
    check(!FileManager.default.fileExists(atPath: url.appendingPathComponent("d").path), "dropped change")
    equal(try await git.text(["log", "-1", "--format=%as"]), "2020-01-02", "author date is kept")

    commits = try await ids()
    steps = try await repo.rebaseSteps(from: commits[0])
    steps[0].message = "root"
    steps[1].action = .fixup
    try await repo.rebase(steps, from: commits[0])
    equal(try await log().prefix(1), ["root"], "root commit, message of fixup is discarded")
    equal(try await ids().count, 2, "fixup")

    // A conflict in the middle, with a changed message still to be applied after continuing.
    for text in ["one", "two", "three"] {
        try write(text + "\n", url.appendingPathComponent("a"))
        try await git.run(["commit", "--quiet", "-am", text])
    }
    commits = try await ids()
    steps = try await repo.rebaseSteps(from: commits[3])
    steps[0].action = .drop
    steps[1].message = "three, edited"
    do { try await repo.rebase(steps, from: commits[3]); check(false, "rebase has to conflict") } catch is GitError { check(true, "conflict") }
    equal(repo.ongoingOperation(), .rebase, "rebase in progress")
    try await repo.resolve(try await repo.status().conflicts[0], useOurs: false)
    try await repo.resume(.rebase)
    equal(repo.ongoingOperation(), nil, "rebase finished")
    equal(try await log().last, "three, edited", "message is applied after a conflict")

    // Resolving to the base makes the commit vanish. The message must not go to the commit before it.
    try write("four\n", url.appendingPathComponent("a")); try await git.run(["commit", "--quiet", "-am", "four"])
    try write("five\n", url.appendingPathComponent("a"))
    try await git.run(["commit", "--quiet", "-am", "five", "--date=2021-01-01T00:00:00Z"])
    commits = try await ids()
    steps = try await repo.rebaseSteps(from: commits[commits.count - 2])
    steps[0].action = .drop
    steps[1].message = "five, edited"
    do { try await repo.rebase(steps, from: commits[commits.count - 2]) } catch is GitError {}
    try await repo.resolve(try await repo.status().conflicts[0], useOurs: true)
    try await repo.resume(.rebase)
    equal(try await log().last, "three, edited", "message of another commit is untouched")

    steps = try await repo.rebaseSteps(from: try await ids()[1])
    steps[0].action = .squash
    do { try await repo.rebase(steps, from: steps[0].id); check(false, "squash first") } catch is RebaseError { check(true, "squash first") }
    try await git.run(["switch", "--quiet", "-c", "side", "HEAD~1"])
    try write("s\n", url.appendingPathComponent("s")); try await git.run(["add", "-A"]); try await repo.commit(message: "side", amend: false)
    do { _ = try await repo.rebaseSteps(from: try await repo.refs().first { $0.name == "main" }!.target); check(false, "not an ancestor") }
    catch RebaseError.notAncestor { check(true, "not an ancestor") }
    try await repo.merge("main")
    do { _ = try await repo.rebaseSteps(from: try await ids()[0]); check(false, "merge") } catch RebaseError.containsMerge { check(true, "merge") }
}

@MainActor func topology() async throws {
    let (_, libraryGit, library) = try await makeRepository("library")
    try write("lib\n", library.appendingPathComponent("lib"))
    try await libraryGit.run(["add", "-A"]); try await libraryGit.run(["commit", "--quiet", "-m", "lib"])

    let (repo, _, _) = try await makeRepository("parent")
    equal(try await repo.submodules(), [], "no submodules")
    try await repo.addSubmodule(url: library.path, path: "ext/my lib (1)")
    try await repo.commit(message: "add submodule", amend: false)
    var modules = try await repo.submodules()
    equal(modules.map(\.path), ["ext/my lib (1)"], "submodule path")
    equal(modules.map(\.state), [.current], "submodule state")

    // Clone, with progress, then submodules which are not initialized.
    var options = CloneOptions()
    options.url = repo.root.path
    options.destination = temporary.appendingPathComponent("cloned dir").path
    options.includesSubmodules = false
    try await GitGlobal.clone(options) { _ in }
    let clone = try await GitRepository.open(URL(fileURLWithPath: options.destination))
    equal(try await clone.submodules().map(\.state), [.notInitialized], "submodule of a clone")
    try await clone.updateSubmodule(nil)
    modules = try await clone.submodules()
    equal(modules.map(\.state), [.current], "initialized submodule")
    try await clone.removeSubmodule(modules[0])
    equal(try await clone.submodules(), [], "removed submodule")
    options.destination = temporary.appendingPathComponent("failed").path
    options.url = temporary.appendingPathComponent("missing").path
    do { try await GitGlobal.clone(options) { _ in }; check(false, "clone has to fail") } catch let error as GitError {
        check(error.message.contains("missing"), "reason of a failed clone")
    }
    for (url, name) in [("https://x.org/a/b.git", "b"), ("git@x.org:a/b.git", "b"), ("/tmp/c d/", "c d"), ("host:e", "e"), ("", "")] {
        equal(CloneOptions.directoryName(for: url), name, "directory for \(url)")
    }

    let path = temporary.appendingPathComponent("work tree").path
    try await repo.addWorktree(at: path, branch: "topic", createsBranch: true)
    let trees = try await repo.worktrees()
    equal(trees.map(\.branch), ["main", "topic"], "worktrees")
    equal(trees.map(\.isMain), [true, false], "main worktree")
    let linked = try await GitRepository.open(URL(fileURLWithPath: path))
    check(linked.gitDirectory != linked.commonDirectory, "common directory of a worktree")
    try write("x\n", URL(fileURLWithPath: path).appendingPathComponent("x"))
    do { try await repo.removeWorktree(trees[1]); check(false, "changes have to be kept") } catch is GitError { check(true, "changes are kept") }
    try FileManager.default.removeItem(atPath: path)
    check(try await repo.worktrees()[1].isMissing, "missing worktree")
    try await repo.pruneWorktrees()
    equal(try await repo.worktrees().count, 1, "prune")
}

@MainActor func plugins() async throws {
    let (repo, _, _) = try await makeRepository("plug")
    try write("x\n", repo.root.appendingPathComponent("x"))
    try await repo.stage(try await repo.status().unstaged); try await repo.commit(message: "x", amend: false)
    let directory = temporary.appendingPathComponent("plugins")
    let template = try Plugin.createTemplate(in: directory)
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("broken"), withIntermediateDirectories: true)
    var loaded = Plugin.load(from: directory)
    equal(loaded.plugins.count, 1, "template is valid")
    equal(loaded.problems.count, 1, "invalid plugin is reported")
    check(try await loaded.plugins[0].run(in: repo.root, input: .init()).contains("測試 User"), "template output")
    let script = template.appendingPathComponent("run.sh")
    try write("#!/bin/bash\nprintf '%s|' \"$MAGIC_BRANCH\" \"$MAGIC_FILES\" \"$PWD\"\n", script)
    let output = try await loaded.plugins[0].run(in: repo.root, input: .init(branch: "$(touch hacked)", files: ["a b", "c;d"]))
    check(output.hasPrefix("$(touch hacked)|a b\nc;d|") && output.hasSuffix("/plug|"), "input is not interpreted: \(output)")
    try write("#!/bin/bash\necho reason >&2; exit 3\n", script)
    do { _ = try await loaded.plugins[0].run(in: repo.root, input: .init()); check(false, "exit code") } catch let error as GitError {
        equal(error.message, "reason", "error of a plugin")
    }
    try write("{\"name\":\"n\",\"context\":\"file\",\"executable\":\"../../x\"}", template.appendingPathComponent("plugin.json"))
    loaded = Plugin.load(from: directory)
    equal(loaded.plugins.count, 0, "executable outside of the plugin is rejected")
}

let lines = (1...60).map { "line \($0)" }
var edited = lines
edited[2] = "changed 3"; edited[3] = "changed 4"; edited.insert("inserted 更", at: 20); edited.remove(at: 45); edited.append("tail")

parsing()
graph()
do {
    // The groups use separate repositories, so they can run at the same time.
    let base = lines.joined(separator: "\n") + "\n", changed = edited.joined(separator: "\n") + "\n"
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await workflow() }
        group.addTask { try await inspection() }
        group.addTask { try await interactiveRebase() }
        group.addTask { try await topology() }
        group.addTask { try await plugins() }
        group.addTask { try await projectState() }
        group.addTask { try await pushing() }
        group.addTask { try await updating() }
        group.addTask { try await everyday() }
        group.addTask { try await ignoring() }
        group.addTask { try await fetching() }
        group.addTask { try await asking() }
        group.addTask { try await hanging() }
        group.addTask { try await deletedConflicts() }
        group.addTask { try await pulling() }
        group.addTask { try await cancellingWithLock() }
        group.addTask { try await undoingResets() }
        group.addTask { try await undoingDiscards() }
        group.addTask { try await undoingCommits() }
        group.addTask { try await undoingDeletions() }
        group.addTask { try await diffLayout() }
        group.addTask { try await partialStaging("modified", old: base, new: changed) }
        group.addTask { try await partialStaging("crlf", old: base.replacingOccurrences(of: "\n", with: "\r\n"),
                                                 new: changed.replacingOccurrences(of: "\n", with: "\r\n")) }
        group.addTask { try await partialStaging("added", old: nil, new: "a\nb\nc\nd\n") }
        group.addTask { try await partialStaging("deleted", old: "a\nb\nc\nd\n", new: nil) }
        group.addTask { try await partialStaging("latin1", old: "caf\u{e9}\nb\nc\n", new: "caf\u{e8}\nb\nna\u{ef}ve\nc\n", encoding: .isoLatin1) }
        group.addTask { try await partialDiscarding("modified", old: base, new: changed) }
        group.addTask { try await partialDiscarding("crlf", old: base.replacingOccurrences(of: "\n", with: "\r\n"),
                                                 new: changed.replacingOccurrences(of: "\n", with: "\r\n")) }
        group.addTask { try await partialDiscarding("added", old: nil, new: "a\nb\nc\nd\n") }
        group.addTask { try await partialDiscarding("deleted", old: "a\nb\nc\nd\n", new: nil) }
        group.addTask { try await partialDiscarding("latin1", old: "caf\u{e9}\nb\nc\n", new: "caf\u{e8}\nb\nna\u{ef}ve\nc\n", encoding: .isoLatin1) }
        try await group.waitForAll()
    }
} catch {
    check(false, "unexpected error: \(error)")
}
try? FileManager.default.removeItem(at: temporary)
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
