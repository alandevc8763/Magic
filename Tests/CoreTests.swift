import Foundation
import GitCore

// Checks the core against real repositories. "CoreTests bench <repo>" measures loading a history instead.

var failures = 0, passed = 0
// A lost process or continuation shall fail the run instead of blocking it.
alarm(60)
// Git refuses to clone submodules from local directories by default.
setenv("GIT_ALLOW_PROTOCOL", "file", 1)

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
    var changes = try await repo.fetch(asking: false)
    equal(changes, [], "nothing new")

    // Somebody else pushes two commits and a branch, and deletes another one.
    try await git.run(["clone", "--quiet", server.path, other.path])
    let there = GitRunner(directory: other)
    try await commit("2", in: other)
    try await commit("3", in: other)
    try await there.run(["push", "--quiet", "origin", "main", "main:topic/新"])
    try await there.run(["push", "--quiet", "origin", "--delete", "old"])
    changes = try await repo.fetch(asking: false)
    equal(changes.map { "\($0.name) \($0.newCommits) \($0.isNewBranch)" }, ["origin/main 2 false", "origin/topic/新 0 true"], "new commits and a new branch")
    let names = try await repo.refs().map(\.fullName).sorted()
    equal(names, ["refs/heads/main", "refs/heads/mine", "refs/remotes/origin/main", "refs/remotes/origin/topic/新", "refs/tags/local-tag"],
          "only the remote branch is forgotten")
    let status = try await repo.status()
    equal([status.behind, status.unstaged.count, status.staged.count], [2, 0, 0], "nothing is merged")
    changes = try await repo.fetch()
    equal(changes, [], "reported once")

    // Going back to an older commit brings nothing new.
    try await there.run(["push", "--quiet", "--force", "origin", "HEAD~1:main"])
    changes = try await repo.fetch()
    equal(changes, [], "a branch set back has no new commits")

    // One remote which cannot be reached.
    try await git.run(["remote", "add", "gone", temporary.appendingPathComponent("missing.git").path])
    do { try await repo.fetch(asking: false); check(false, "missing remote") } catch { check(true, "missing remote") }
    try await there.run(["push", "--quiet", "origin", "main"])
    changes = try await repo.fetch(asking: false)
    equal(changes.map { "\($0.name) \($0.newCommits)" }, ["origin/main 1"], "the other remote is still reported")
    try await git.run(["remote", "remove", "gone"])

    // All branches of a remote are new the first time.
    try await git.run(["remote", "add", "second", server.path])
    changes = try await repo.fetch()
    equal(changes, [], "a remote fetched for the first time is not reported")
    try await git.run(["remote", "remove", "second"])

    // A mirror is fetched into the local branches and tags, which must survive.
    try await git.run(["config", "remote.origin.fetch", "+refs/tags/*:refs/tags/*"])
    try await repo.fetch()
    let tags = try await git.text(["tag"])
    equal(tags, "local-tag", "local tags are not pruned")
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
        do { try await repo.discard(patch) } catch { check(false, "discard \(name): \(error.localizedDescription)"); return }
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
