#if UITEST
import AppKit
import GitCore
import SwiftUI

/// Operates the controls of the real window and captures it. Run on a disposable repository only: it stages, commits and pushes.
/// scripts/uitest.sh prepares such a repository and starts the test.
/// Usage: UITest.app/Contents/MacOS/Magic <repository> <directory for the pictures> [bench | leave-tabs]
/// "UITest.app/Contents/MacOS/Magic restore" afterwards checks that the tabs left by leave-tabs are opened again.
/// With "bench" it only loads and scrolls the history, and changes nothing.
@MainActor
enum UITest {
    private static var failures = 0
    private static var isRunning = false
    private static var output: URL { URL(fileURLWithPath: CommandLine.arguments[2]) }

    static func start(_ store: RepoStore) {
        // Further windows are opened by the test itself.
        guard !isRunning else { return }
        isRunning = true
        guard CommandLine.arguments.count > 2 else {
            // Opened again by the updater: scripts/updatetest.sh looks for this.
            UserDefaults.standard.set(store.repo.root.path, forKey: "reopened")
            return
        }
        setvbuf(stdout, nil, _IONBF, 0)
        Task {
            await run(store)
            print(failures == 0 ? "UI test passed" : "UI test: \(failures) failed")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func check(_ condition: Bool, _ name: String) {
        print(condition ? "ok   \(name)" : "FAIL \(name.replacingOccurrences(of: "\n", with: " / "))")
        if !condition { failures += 1 }
    }

    private static func wait(_ name: String, seconds: Double = 8, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 30_000_000) }
        check(condition(), name)
    }

    private static func views<T: NSView>(_ type: T.Type) -> [T] {
        func search(_ view: NSView) -> [T] { (view as? T).map { [$0] } ?? [] + view.subviews.flatMap(search) }
        return [mainWindow, mainWindow?.attachedSheet].compactMap { $0?.contentView?.superview ?? $0?.contentView }.flatMap(search)
    }

    private static func capture(_ name: String, _ given: NSWindow? = nil) async {
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let main = given ?? mainWindow else { check(false, "window for \(name)"); return }
        let window = main.attachedSheet ?? main
        var representation: NSBitmapImageRep?
        // An app may capture its own windows without the permission to record the screen.
        if let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming]),
           image.width > 10 {
            representation = NSBitmapImageRep(cgImage: image)
        } else if let view = window.contentView?.superview, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            print("note: \(name) is drawn from the views, not captured from the screen")
            view.cacheDisplay(in: view.bounds, to: bitmap)
            representation = bitmap
        }
        try? representation?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }

    private static var mainWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.tabbingIdentifier == "repo" } }

    private static func host(_ view: some View, _ title: String) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private static func run(_ store: RepoStore) async {
        NSApp.activate(ignoringOtherApps: true)
        print("language: \(Bundle.main.preferredLocalizations.first ?? "none"), \(L("Commit History"))")
        if let id = ProcessInfo.processInfo.environment["UITEST_TERMINAL"] {
            // Opens a real terminal, so this is not part of the complete test.
            UserDefaults.standard.set(id, forKey: Preferences.Key.terminalApp)
            defer { UserDefaults.standard.removeObject(forKey: Preferences.Key.terminalApp) }
            await wait("repository") { store.status.head != nil && mainWindow != nil }
            await capture("29-terminal-button")
            // The commands of a repository work on the active window only.
            NSApp.activate(ignoringOtherApps: true)
            mainWindow?.makeKeyAndOrderFront(nil)
            await wait("active window") { NSApp.isActive && mainWindow?.isKeyWindow == true }
            try? await Task.sleep(nanoseconds: 500_000_000)
            // Whoever starts the test looks for the shell.
            press("t", 17, [.command, .control])
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            check(NSApp.modalWindow == nil, "no error")
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"] == "shortcuts" {
            await wait("repository") { store.status.head != nil && mainWindow != nil }
            await shortcuts(store)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"].map({ ["remote", "timer"].contains($0) }) == true {
            await wait("history") { store.rows.count > 50 && store.status.head != nil && store.busy == nil }
            await remoteNews(store)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"] == "windows" {
            await wait("history") { store.rows.count > 50 && store.status.head != nil && store.busy == nil }
            await windows(store)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"] == "review" {
            await wait("history") { store.rows.count > 50 && store.status.head != nil && store.busy == nil }
            await review(store)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"] == "access" {
            await wait("history") { store.rows.count > 50 && store.status.head != nil && store.busy == nil }
            await access(store)
            return
        }
        if ProcessInfo.processInfo.environment["UITEST_ONLY"] == "everyday" {
            await wait("history") { store.rows.count > 50 && store.status.head != nil }
            await everyday(store)
            return
        }
        if CommandLine.arguments.contains("update") {
            await wait("the update is downloaded", seconds: 20) { if case .ready = UpdateStore.shared.state { return true } else { return false } }
            await capture("update")
            store.perform("sleep") { _ in try await Task.sleep(nanoseconds: 500_000_000) }
            check(RepoStore.runningCommands == 1, "a running command is noticed")
            await wait("command finished") { RepoStore.runningCommands == 0 }
            guard failures == 0 else { return }
            print("relaunching")
            if CommandLine.arguments.contains("quit") { NSApp.terminate(nil) } else { UpdateStore.shared.relaunch() }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            check(false, "quit")
            return
        }
        if CommandLine.arguments.contains("restore") {
            // Started again after a run was left with two tabs, or after this one: the number must not grow.
            await wait("tabs are restored") { (mainWindow?.tabbedWindows?.count ?? 0) >= 2 }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            print("     \(mainWindow?.tabbedWindows?.count ?? 0) tabs")
            check(NSApp.windows.filter { $0.tabbingIdentifier == "repo" }.count == mainWindow?.tabbedWindows?.count, "all repositories are in one window")
            await wait("the history of the visible tab is loaded") { views(NSTableView.self).contains { $0.accessibilityLabel() == L("Commit History") && $0.numberOfRows > 0 } }
            // Quit like a user, which saves the windows again.
            print(failures == 0 ? "UI test passed" : "UI test: \(failures) failed")
            NSApp.terminate(nil)
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        // A draft left by an earlier run.
        store.message = ""
        let started = Date()
        await wait("first rows shown") { !store.rows.isEmpty }
        print("     first rows after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        await wait("history loaded", seconds: 30) { !store.isLoadingHistory }
        print("     \(store.rows.count) commits after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        await wait("details of HEAD") { store.details?.id == store.status.head && (store.commitDiff != nil || store.details?.files.isEmpty == true) }
        await capture("1-history")

        guard let history = views(NSTableView.self).first(where: { $0.accessibilityLabel() == L("Commit History") }) else {
            check(false, "history table exists"); return
        }
        check(history.numberOfRows == store.rows.count, "all commits are in the table")
        let scrollStart = Date()
        let steps = 200
        for i in 1...steps {
            history.scrollRowToVisible(i * (history.numberOfRows - 1) / steps)
            history.window?.displayIfNeeded()
        }
        print(String(format: "     scrolling: %.1f ms per jump", Date().timeIntervalSince(scrollStart) * 1000 / Double(steps)))
        if CommandLine.arguments.contains("bench") { return }
        history.selectRowIndexes([10], byExtendingSelection: false)
        await wait("selecting a row loads its details") { store.details?.id == store.rows[10].id }
        store.search = "fix"
        await wait("search") { store.matches?.isEmpty == false && history.numberOfRows == store.matches?.count }
        await capture("2-search")
        store.search = ""
        await wait("search cleared") { history.numberOfRows == store.rows.count }

        store.section = .changes
        await wait("changes listed") { !store.status.unstaged.isEmpty }
        store.unstagedSelection = ["README.md"]
        await wait("working tree diff") { store.workingDiff?.hunks.count == 2 }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard let diff = views(NSTableView.self).first(where: { $0.accessibilityLabel() == L("Diff") }) else {
            check(false, "diff table exists"); return
        }
        diff.selectRowIndexes([1, 2], byExtendingSelection: false)
        await capture("3-changes")
        let button = views(NSButton.self).first { $0.title == L("Stage Hunk") }
        check(button != nil, "hunk button")
        button?.performClick(nil)
        await wait("only the hunk is staged") {
            store.status.staged.contains { $0.path == "README.md" } && store.status.unstaged.contains { $0.path == "README.md" }
        }

        let text = "UI test 提交"
        views(NSTextView.self).first { $0.isEditable && !$0.isFieldEditor }?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        await wait("message typed into the editor") { store.message == text }
        await wait("ready to commit") { store.canCommit }
        await capture("4-ready")
        let before = store.status.head
        store.commit()
        await wait("committed") { store.status.head != before && store.status.staged.isEmpty && store.message.isEmpty }
        check(store.status.unstaged.contains { $0.path == "README.md" }, "the other hunk is still uncommitted")
        store.section = .history
        await wait("history shows the commit") { store.rows.first?.commit.subject == text }
        await wait("one commit ahead") { store.status.ahead == 1 }
        store.push()
        await wait("push asks for the target") { mainWindow?.attachedSheet != nil }
        check(store.pushRequest?.target == PushTarget(remote: "origin", branch: "main"), "the upstream is preselected")
        await capture("20-push")
        pressReturn()
        await wait("pushed") { store.status.ahead == 0 && store.busy == nil && mainWindow?.attachedSheet == nil }

        store.pushRequest = PushRequest(branch: "main", target: PushTarget(remote: "origin", branch: "feature/widgets"))
        await wait("push into another branch") { mainWindow?.attachedSheet != nil }
        await capture("21-push-other")
        store.pushRequest = nil
        await wait("push cancelled") { mainWindow?.attachedSheet == nil }
        store.push()
        await wait("push sheet again") { mainWindow?.attachedSheet != nil }
        try? await Task.sleep(nanoseconds: 400_000_000)
        check(choose("backup") != nil, "the remote is chosen in the menu")
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(choose(L("Other name…"))?.contains(L("\("main") (new)")) == true, "a new branch is offered on the other remote")
        await capture("23-push-new-name")
        check(choose(L("\("main") (new)")) != nil, "back to the suggested branch")
        await capture("22-push-backup")
        pressReturn()
        await wait("pushed to the other remote") { store.refs.contains { $0.fullName == "refs/remotes/backup/main" } && store.busy == nil }
        check(store.status.upstream == "origin/main", "upstream is unchanged")

        let outside = "outside-\(UUID().uuidString).txt"
        let file = store.repo.root.appendingPathComponent(outside)
        try? Data("x\n".utf8).write(to: file)
        await wait("a change made outside the app is noticed") { store.status.unstaged.contains { $0.path == outside } }
        store.perform(L("Switch Branch")) { try await $0.switchTo(branch: "missing") }
        await wait("a failure is reported") { store.error != nil }
        await capture("5-error")
        store.error = nil
        await wait("alert closed") { mainWindow?.attachedSheet == nil }
        await files(store)
        await rebase(store)
        await topology(store)
        await plugins(store)
        await everyday(store)
        await remoteNews(store)
        await access(store)
        await review(store)
        await shortcuts(store)
        await windows(store)
        await projects(store)
    }

    /// Opens the menus of the sheet until one has the item, and chooses it. Returns the titles of that menu.
    private static func choose(_ title: String) -> [String]? {
        var titles: [String]?
        // macOS closes the menus of an app in the background, so two UI tests cannot run at the same time.
        guard let content = mainWindow?.attachedSheet?.contentView else { return nil }
        // Another app coming to the front closes the menu, too, hence more than one attempt.
        for popup in (0..<3).flatMap({ _ in views(NSPopUpButton.self) }) where popup.isDescendant(of: content) && titles == nil {
            // SwiftUI fills a menu only when it opens, and opening blocks until the menu is closed.
            var menu: NSMenu?
            let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated { menu = note.object as? NSMenu }
            }
            // Closing has no effect until the menu is really open, so it is repeated.
            let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let menu else { return }
                    if titles == nil, let index = menu.items.firstIndex(where: { $0.title == title }) {
                        titles = menu.items.map(\.title)
                        menu.performActionForItem(at: index)
                    }
                    menu.cancelTracking()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            NSApp.activate(ignoringOtherApps: true)
            popup.performClick(nil)
            timer.invalidate()
            NotificationCenter.default.removeObserver(observer)
        }
        return titles
    }

    /// Clicks into the sheet. The controls of SwiftUI are not views of their own, so they are found by their place only.
    private static func click(x: CGFloat, fromTop: CGFloat) async {
        guard let sheet = mainWindow?.attachedSheet, let height = sheet.contentView?.bounds.height else { check(false, "sheet to click"); return }
        await click(sheet, NSPoint(x: x, y: height - fromTop))
    }

    /// The button in the lower right corner.
    private static func clickMainButton() async {
        guard let sheet = mainWindow?.attachedSheet, let width = sheet.contentView?.bounds.width else { check(false, "sheet to click"); return }
        await click(sheet, NSPoint(x: width - 55, y: 40))
    }

    private static func click(_ window: NSWindow, _ point: NSPoint) async {
        // The first click into an inactive window only activates it.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await wait("window is active") { NSApp.isActive && window.isKeyWindow }
        // The release is queued first, as pressing blocks until it arrives.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private static func pressReturn() {
        guard let sheet = mainWindow?.attachedSheet,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                           isARepeat: false, keyCode: 36) else { check(false, "sheet for Return"); return }
        check(sheet.performKeyEquivalent(with: event), "Return presses the default button")
    }

    private static func files(_ store: RepoStore) async {
        store.openFile(FileTarget(path: "README.md", mode: .history))
        await wait("file history") { views(NSTableView.self).contains { $0.numberOfRows > 50 && $0.accessibilityLabel() != L("Commit History") } }
        await wait("diff of a version") { views(NSTableView.self).contains { $0.accessibilityLabel() == L("Diff") && $0.numberOfRows > 0 } }
        await capture("6-file-history")
        store.replaceFile(FileTarget(path: "README.md", mode: .blame))
        await wait("blame") { views(NSTableView.self).contains { $0.accessibilityLabel() == "Blame" && $0.numberOfRows > 100 } }
        views(NSTableView.self).first { $0.accessibilityLabel() == "Blame" }?.selectRowIndexes([10], byExtendingSelection: false)
        await capture("7-blame")
        store.goBack()
        check(store.section == .history, "back to the history")
        store.isFindingFile = true
        await wait("file finder") { mainWindow?.attachedSheet != nil && views(NSTableView.self).contains { $0.numberOfRows == 200 } }
        await capture("8-find-file")
        store.isFindingFile = false
        await wait("file finder closed") { mainWindow?.attachedSheet == nil }
    }

    private static func rebase(_ store: RepoStore) async {
        // Rebase needs a clean working tree.
        store.perform("Stash") { try await $0.stashPush(message: "ui") }
        await wait("stashed") { store.busy == nil && store.status.changeCount == 0 && store.stashes.count == 1 }
        store.perform("commits") { repo in
            for name in ["first", "second", "third"] {
                try Data(name.utf8).write(to: repo.root.appendingPathComponent("rebase-" + name))
                try await repo.stage([FileChange(path: "rebase-" + name, kind: .untracked)])
                try await repo.commit(message: name, amend: false)
            }
        }
        await wait("three commits") { store.rows.first?.commit.subject == "third" && store.busy == nil }
        guard store.rows.count > 3 else { return }
        store.startRebase(from: store.rows[2].id)
        await wait("rebase sheet") { store.rebasePlan?.steps.count == 3 && mainWindow?.attachedSheet != nil }
        await capture("9-rebase")
        guard var steps = store.rebasePlan?.steps else { return }
        let first = steps[0].id
        store.rebasePlan = nil
        await wait("rebase sheet closed") { mainWindow?.attachedSheet == nil }
        steps[0].message = "edited"
        steps[2].action = .squash
        store.perform("Rebase") { [steps] in try await $0.rebase(steps, from: first) }
        await wait("rebased") { store.busy == nil && store.rows.prefix(2).map(\.commit.subject) == ["second", "edited"] }
    }

    private static func topology(_ store: RepoStore) async {
        store.topologyPrompt = TwoFieldPrompt(kind: .worktree)
        await wait("worktree sheet") { mainWindow?.attachedSheet != nil }
        await capture("10-worktree")
        store.topologyPrompt = nil
        await wait("worktree sheet closed") { mainWindow?.attachedSheet == nil }
        store.topologyPrompt = TwoFieldPrompt(kind: .submodule)
        await wait("submodule sheet") { mainWindow?.attachedSheet != nil }
        await capture("42-submodule")
        store.topologyPrompt = nil
        await wait("worktree sheet closed") { mainWindow?.attachedSheet == nil }
        let path = store.repo.root.deletingLastPathComponent().appendingPathComponent("linked").path
        store.perform("worktree") { try await $0.addWorktree(at: path, branch: "linked", createsBranch: true) }
        await wait("worktree in the sidebar") { store.worktrees.count == 2 && store.busy == nil }
        let library = store.repo.root.deletingLastPathComponent().appendingPathComponent("library.git").path
        store.perform("submodule") { try await $0.addSubmodule(url: library, path: "ext/library") }
        await wait("submodule in the sidebar", seconds: 15) { store.submodules.contains { $0.path == "ext/library" && $0.state == .current } }
        await capture("11-topology")
        store.openRepository?(path)
        await wait("second repository opens in a tab") { mainWindow?.tabbedWindows?.count == 2 }
        await capture("12-tabs", mainWindow?.tabGroup?.selectedWindow)
        let other = mainWindow?.tabbedWindows?.first { $0.title == "linked" }
        await wait("tab is titled") { mainWindow?.tabbedWindows?.contains { $0.title == "linked" } == true }
        if CommandLine.arguments.contains("leave-tabs") {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            NSApp.terminate(nil)
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        other?.close()
    }

    private static func plugins(_ store: RepoStore) async {
        let plugins = PluginStore.shared
        do { _ = try Plugin.createTemplate(in: PluginStore.directory) } catch { check(false, "template: \(error)") }
        plugins.reload()
        check(plugins.active(for: .repository).isEmpty, "a new plugin is off")
        guard let plugin = plugins.plugins.first else { check(false, "plugin found"); return }
        plugins.setEnabled(plugin, true)
        check(plugins.active(for: .repository).count == 1, "plugin enabled")
        store.run(plugin)
        await wait("plugin output") { store.pluginOutput?.text.isEmpty == false && mainWindow?.attachedSheet != nil }
        await capture("13-plugin")
        store.pluginOutput = nil
        await wait("plugin output closed") { mainWindow?.attachedSheet == nil }
    }

    private static func remoteNews(_ store: RepoStore) async {
        // Somebody else pushes to the remote.
        let folder = store.repo.root.deletingLastPathComponent(), other = folder.appendingPathComponent("colleague")
        do {
            try await GitRunner(directory: folder).run(["clone", "--quiet", folder.appendingPathComponent("remote.git").path, other.path])
            let git = GitRunner(directory: other)
            // Also reached if the other tests have left the local branch elsewhere.
            if let head = store.status.head { try await git.run(["fetch", "--quiet", store.repo.root.path, "\(head)"]); try await git.run(["reset", "--quiet", "--hard", "\(head)"]) }
            for name in ["Snow", "Fog"] {
                try Data(name.utf8).write(to: other.appendingPathComponent(name + ".txt"))
                try await git.run(["add", "."])
                try await git.run(["-c", "user.name=Lina", "-c", "user.email=lina@example.com", "commit", "--quiet", "-m", "Forecast for " + name.lowercased()])
            }
            try await store.repo.push(store.status.branch ?? "main", to: PushTarget(remote: "origin", branch: "main"), setUpstream: true, tags: false,
                                      replacing: store.refs.first { $0.name == "origin/main" }?.target)
            try await git.run(["push", "--quiet", "origin", "HEAD:refs/heads/main", "HEAD:refs/heads/feature/fog"])
            try await git.run(["push", "--quiet", "origin", "--delete", "feature/widgets"])
        } catch { check(false, "colleague: \(error.localizedDescription)"); return }
        store.refresh()
        await wait("upstream is set") { store.status.upstream == "origin/main" && store.status.ahead == 0 && store.status.behind == 0 }
        check(store.refs.contains { $0.name == "origin/feature/widgets" }, "not fetched yet")

        let usesTimer = ProcessInfo.processInfo.environment["UITEST_ONLY"] == "timer"
        if usesTimer { check(Preferences.fetchMinutes == Preferences.defaultFetchMinutes, "on by default") } else {
            store.fetchInBackground()
            // Has to wait for the one in the background.
            store.fetch()
        }
        await wait("news", seconds: usesTimer ? 70 : 8) { store.busy == nil && store.remoteNews.count == 2 && store.status.behind == 2 }
        check(store.remoteNews.contains { $0.name == "origin/main" && $0.newCommits == 2 } && store.remoteNews.contains { $0.isNewBranch }, "commits and a branch: \(store.remoteNews)")
        check(!store.refs.contains { $0.name == "origin/feature/widgets" }, "deleted remote branch is forgotten")
        check(store.refs.contains { $0.fullName == "refs/heads/feature/widgets" }, "local branch stays")
        check(store.error == nil, "no error: \(store.error ?? "")")
        await capture("30-remote-news")
        store.pull(.fastForward)
        await wait("pulled") { store.busy == nil && store.status.behind == 0 && !store.remoteNews.contains { $0.name == "origin/main" } }
        store.remoteNews = []
        check(usesTimer || Preferences.fetchMinutes == 0, "can be turned off")
    }

    /// The ways to show a diff, and undoing.
    private static func review(_ store: RepoStore) async {
        let root = store.repo.root, git = GitRunner(directory: root), keys = [Preferences.Key.splitsDiff, Preferences.Key.ignoresSpace]
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        defer { keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
        func put(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        func picture(_ color: NSColor, _ side: Int) -> Data {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 8, y: 8, width: side - 16, height: side - 16)).fill()
            NSGraphicsContext.restoreGraphicsState()
            return bitmap.representation(using: .png, properties: [:])!
        }
        let code = "func forecast(for place: Place) -> Forecast {\n    let zone = place.timeZone\n    let wind = speed.rounded()\n    if wind > 50 {\n        warn(\"Storm\")\n    }\n    return Forecast(zone: zone, wind: wind)\n}\n"
        do {
            try await git.run(["reset", "--quiet", "--hard"]); try await git.run(["clean", "--quiet", "--force", "-d"])
            try put("review.swift", code); try picture(.systemOrange, 160).write(to: root.appendingPathComponent("sun.png"))
            try await git.run(["add", "."])
            try await git.run(["-c", "user.name=Lina", "-c", "user.email=lina@example.com", "commit", "--quiet", "-m", "Warn about storms"])
            try put("review.swift", code.replacingOccurrences(of: "speed.rounded()", with: "gusts.rounded(.up)").replacingOccurrences(of: "wind > 50", with: "wind > 75")
                .replacingOccurrences(of: "        warn", with: "      warn").replacingOccurrences(of: "    return", with: "    log(wind)\n    return"))
            try picture(.systemBlue, 220).write(to: root.appendingPathComponent("sun.png"))
        } catch { check(false, "files: \(error.localizedDescription)"); return }
        store.section = .changes
        store.refresh()
        await wait("two changes") { store.busy == nil && store.status.unstaged.count == 2 }
        store.unstagedSelection = ["review.swift"]
        await wait("diff") { store.workingDiff?.changedLines.count == 7 }
        await capture("35-line-changes")
        func table() -> NSTableView? { views(CopyingTableView.self).first }
        let rows = table()?.numberOfRows ?? 0
        UserDefaults.standard.set(true, forKey: Preferences.Key.splitsDiff)
        await wait("side by side") { (table()?.numberOfRows ?? 0) < rows && (table()?.numberOfRows ?? 0) > 0 }
        // A pair is staged with both of its lines.
        if let table = table() {
            table.selectRowIndexes([3], byExtendingSelection: false)
            await capture("36-side-by-side")
            let window = table.window
            let frame = window?.frame ?? .zero
            window?.setContentSize(NSSize(width: 1000, height: 640))
            try? await Task.sleep(nanoseconds: 300_000_000)
            check(abs(table.tableColumns[0].width - (table.enclosingScrollView?.contentSize.width ?? 0)) < 1, "fits after resizing")
            window?.setFrame(frame, display: true)
        }
        UserDefaults.standard.set(true, forKey: Preferences.Key.ignoresSpace)
        await wait("white space is ignored") { store.workingDiff?.ignoresSpace == true && store.workingDiff?.changedLines.count == 5 }
        await capture("37-ignore-space")
        UserDefaults.standard.set(false, forKey: Preferences.Key.ignoresSpace)
        UserDefaults.standard.set(false, forKey: Preferences.Key.splitsDiff)
        await wait("white space is shown") { store.workingDiff?.changedLines.count == 7 }
        store.unstagedSelection = ["sun.png"]
        await wait("pictures") { store.workingDiff?.images?.old != nil && store.workingDiff?.images?.new != nil }
        await capture("38-picture")

        // Discard, and bring it back with the sheet.
        store.discard(store.status.unstaged)
        store.confirmation?.action()
        store.confirmation = nil
        await wait("discarded") { store.busy == nil && store.status.changeCount == 0 }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        await wait("window for the shortcut") { NSApp.isActive && mainWindow?.isKeyWindow == true && mainWindow?.attachedSheet == nil }
        press("z", 6, [.command, .option])
        await wait("undo sheet") { mainWindow?.attachedSheet != nil }
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture("39-undo-discard")
        pressReturn()
        await wait("changes are back") { store.busy == nil && store.status.unstaged.count == 2 && mainWindow?.attachedSheet == nil }

        guard let head = store.status.head, let branch = store.status.branch, store.rows.count > 3 else { check(false, "history"); return }
        let target = store.rows[2].id
        store.perform("reset") { try await $0.reset(branch, to: target, mode: .hard) }
        // Git leaves the folder of a submodule which is not in the older commit.
        await wait("reset to an older commit") {
            store.busy == nil && store.status.head == target && !(store.status.staged + store.status.unstaged).contains { $0.path != "ext/library/" }
        }
        store.isUndoing = true
        await wait("undo sheet") { mainWindow?.attachedSheet != nil }
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture("40-undo-reset")
        pressReturn()
        await wait("reset is undone") { store.busy == nil && store.status.head == head && store.status.unstaged.count == 2 }

        // The message of a commit can be used again.
        store.stage(store.status.unstaged)
        await wait("staged") { store.busy == nil && store.status.staged.count == 2 }
        store.message = "Warn later"
        store.commit()
        await wait("committed") { store.busy == nil && store.status.changeCount == 0 && store.message.isEmpty }
        let point = try? await store.repo.restorePoints().first
        if let point { store.undo(point) }
        await wait("commit is undone") { store.busy == nil && store.status.head == head && store.status.staged.count == 2 && store.message == "Warn later" }
        store.message = ""
        check(store.error == nil, "no error: \(store.error ?? "")")
        _ = try? await git.run(["reset", "--quiet", "--hard"])
        store.refresh()
        await wait("clean") { store.status.changeCount == 0 }
    }

    /// A server which hangs, one which wants a password, and one which is not known.
    private static func access(_ store: RepoStore) async {
        let folder = store.repo.root.deletingLastPathComponent(), git = GitRunner(directory: store.repo.root)
        guard let port = try? String(contentsOf: folder.appendingPathComponent("port"), encoding: .utf8) else { check(false, "test server"); return }
        let server = "http://127.0.0.1:\(port)/"
        func use(_ url: String) async {
            do { try await git.run(["remote", "set-url", "origin", url]) } catch { check(false, "address: \(error.localizedDescription)") }
        }
        let original = (try? await store.repo.fetchURL(of: "origin")) ?? ""
        do {
            // The other tests can have added remotes, which would be fetched as well.
            for remote in store.remotes where remote != "origin" { try await store.repo.removeRemote(remote) }
            try await GitRunner(directory: folder.appendingPathComponent("remote.git")).run(["update-server-info"])
        } catch { check(false, "remotes: \(error.localizedDescription)") }
        store.error = nil

        await use(server + "hang.git")
        store.fetchInBackground()
        try? await Task.sleep(nanoseconds: 500_000_000)
        // Takes over from the one in the background, which hangs as well.
        store.fetch()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check(store.busy != nil && store.canCancel, "hanging fetch can be cancelled")
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        await capture("31-cancel")
        press(".", 47, .command)
        await wait("cancelled", seconds: 3) { store.busy == nil }
        check(store.error == nil && store.fetchProblem == nil, "cancelling is no error: \(store.error ?? "")")

        await use(server + "remote.git")
        store.fetchInBackground()
        await wait("failure in the background is shown") { store.fetchProblem?.needsSignIn == true }
        check(store.error == nil && store.signIn.requests.isEmpty, "nothing is asked in the background")
        await capture("32-fetch-problem")

        func fields(_ view: NSView?) -> [NSTextField] {
            guard let view else { return [] }
            return ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(fields)
        }
        func signIn(_ password: String) async {
            store.fetch()
            await wait("sign-in sheet") { fields(mainWindow?.attachedSheet?.contentView).count == 2 }
            for (field, text) in zip(fields(mainWindow?.attachedSheet?.contentView), ["mei", password]) {
                mainWindow?.attachedSheet?.makeFirstResponder(field)
                (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        await signIn("wrong")
        pressReturn()
        await wait("wrong password is an error") { store.busy == nil && store.error != nil }
        store.error = nil
        await wait("alert is closed") { mainWindow?.attachedSheet == nil }
        await signIn("secret")
        await capture("33-sign-in")
        pressReturn()
        await wait("signed in") { store.busy == nil && store.fetchProblem == nil && store.lastFetch != nil && mainWindow?.attachedSheet == nil }
        check(store.error == nil, "no error: \(store.error ?? "")")

        store.fetch()
        await wait("asked again") { mainWindow?.attachedSheet != nil }
        store.signIn.refuse()
        await wait("refused") { store.busy == nil && mainWindow?.attachedSheet == nil }
        check(store.error == nil, "refusing is no error: \(store.error ?? "")")

        // What ssh asks, with the program ssh would start.
        let question = "The authenticity of host 'git.example.com (192.0.2.7)' can't be established.\nED25519 key fingerprint is SHA256:Wd0y3Zl4vQ8cX1fJ7mNpR2sTuVbA6eKhG9iLoYxEzQk.\nThis key is not known by any other names.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
        let environment = store.signIn.environment(), program = Bundle.main.executablePath
        let answer = Task { try await GitRunner(directory: folder, executable: program, environment: environment).run([question]) }
        await wait("unknown server") { mainWindow?.attachedSheet != nil }
        await capture("34-unknown-server")
        await clickMainButton()
        await wait("sheet is closed") { mainWindow?.attachedSheet == nil }
        check((try? await answer.value) == Data("yes\n".utf8), "trusted")
        await use(original)
        store.refresh()
    }

    /// Used instead of opening a real terminal.
    static var openTerminal: ((String) -> Void)?

    /// Presses a shortcut as the keyboard does.
    private static func press(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: mainWindow?.windowNumber ?? 0, context: nil, characters: key,
                                            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) { NSApp.postEvent(event, atStart: false) }
        }
    }

    private static func shortcuts(_ store: RepoStore) async {
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        await wait("active window") { NSApp.isActive && mainWindow?.isKeyWindow == true && ActiveRepo.shared.store === store }
        try? await Task.sleep(nanoseconds: 300_000_000)
        press("1", 18, .command)
        await wait("⌘1") { store.section == .changes }
        press("2", 19, .command)
        await wait("⌘2") { store.section == .history }
        var opened: [String] = []
        openTerminal = { opened.append($0) }
        press("t", 17, [.command, .control])
        await wait("⌃⌘T") { opened == [store.repo.root.path] }
        openTerminal = nil
        press("o", 31, [.command, .shift])
        await wait("⇧⌘O") { store.isFindingFile && mainWindow?.attachedSheet != nil }
        store.isFindingFile = false
        await wait("file finder is closed") { mainWindow?.attachedSheet == nil }
        press("p", 35, [.command, .shift])
        await wait("⇧⌘P") { store.pushRequest != nil && mainWindow?.attachedSheet != nil }
        store.pushRequest = nil
        await wait("push sheet is closed") { mainWindow?.attachedSheet == nil }
    }

    private static func everyday(_ store: RepoStore) async {
        // Leave a clean working tree behind the other tests.
        store.perform("commit") { repo in
            try await repo.stage(try await repo.status().unstaged)
            if try await !repo.status().staged.isEmpty { try await repo.commit(message: "everything", amend: false) }
        }
        await wait("clean working tree") { store.busy == nil && store.status.changeCount == 0 && store.status.head != nil }

        // Discard one of two hunks with its button.
        let readme = store.repo.root.appendingPathComponent("README.md")
        let original = (try? String(contentsOf: readme, encoding: .utf8)) ?? ""
        var lines = original.components(separatedBy: "\n")
        lines[0] = "first change"
        lines[lines.count - 2] = "last change"
        try? lines.joined(separator: "\n").write(to: readme, atomically: true, encoding: .utf8)
        store.section = .changes
        await wait("change is noticed") { store.status.unstaged.contains { $0.path == "README.md" } }
        store.unstagedSelection = ["README.md"]
        await wait("two hunks") { store.workingDiff?.hunks.count == 2 }
        try? await Task.sleep(nanoseconds: 300_000_000)
        await capture("24-discard-hunk")
        views(NSButton.self).first { $0.title == L("Discard Hunk…") && !$0.isHidden }?.performClick(nil)
        await wait("discarding asks first") { store.confirmation != nil && mainWindow?.attachedSheet != nil }
        check((try? String(contentsOf: readme, encoding: .utf8))?.contains("first change") == true, "nothing is discarded yet")
        await capture("25-discard-confirm")
        views(NSButton.self).first { $0.title == L("Discard") && $0.window == mainWindow?.attachedSheet }?.performClick(nil)
        await wait("one hunk is discarded") { store.busy == nil && store.workingDiff?.hunks.count == 1 }
        let left = (try? String(contentsOf: readme, encoding: .utf8)) ?? ""
        check(!left.contains("first change") && left.contains("last change"), "the other hunk stays")

        // Ignore a file.
        try? Data("x".utf8).write(to: store.repo.root.appendingPathComponent("debug.log"))
        await wait("new file") { store.status.unstaged.contains { $0.path == "debug.log" } }
        store.ignore([IgnoreRule.fileExtension(of: "debug.log") ?? ""], scope: .local)
        await wait("ignored") { store.busy == nil && !store.status.unstaged.contains { $0.path == "debug.log" } }

        // Reset by one commit, first the sheet with changes to lose.
        guard let head = store.status.head, store.rows.count > 2, let branch = store.status.branch else { check(false, "history"); return }
        store.section = .history
        store.show(store.rows[1].id)
        store.resetRequest = ResetRequest(branch: branch, commit: store.rows[1].id, subject: store.rows[1].commit.subject)
        await wait("reset sheet") { mainWindow?.attachedSheet != nil }
        try? await Task.sleep(nanoseconds: 300_000_000)
        await click(x: 32, fromTop: 156)
        await capture("26-reset-hard")
        let target = store.rows[1].id
        await clickMainButton()
        await wait("reset") { store.busy == nil && store.status.head == target && mainWindow?.attachedSheet == nil }
        // Git leaves the folder of a submodule behind, which the commit has added in the complete test.
        await wait("uncommitted changes are gone") { store.status.staged.isEmpty && store.status.unstaged.allSatisfy { $0.kind == .untracked } }

        // The branch on the remote gets commits which are then replaced.
        store.perform("prepare") { repo in
            try await repo.reset(branch, to: head, mode: .hard)
            try await repo.push(branch, to: PushTarget(remote: "origin", branch: "forced"), setUpstream: false, tags: false)
            try await repo.reset(branch, to: target, mode: .hard)
        }
        await wait("remote is ahead") { store.busy == nil && store.refs.contains { $0.name == "origin/forced" } && store.status.head == target }
        store.pushRequest = PushRequest(branch: branch, target: PushTarget(remote: "origin", branch: "forced"))
        await wait("push sheet") { mainWindow?.attachedSheet != nil }
        // The option appears once the branches are compared.
        func toggles() -> [NSButton] { views(NSButton.self).filter { $0.window == mainWindow?.attachedSheet && $0.frame.height > 0 && !$0.isBordered } }
        await wait("force option") { toggles().count == 3 }
// With the mouse, as performClick selects the mixed state.
        if let toggle = toggles().max(by: { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }), let sheet = toggle.window {
            let frame = toggle.convert(toggle.bounds, to: nil)
            await click(sheet, NSPoint(x: frame.minX + 8, y: frame.midY))
        }
        await capture("27-force-push")
        await clickMainButton()
        await wait("force pushed") { store.busy == nil && store.refs.contains { $0.name == "origin/forced" && $0.target == target } }

        // Remotes and tags
        let path = store.repo.root.deletingLastPathComponent().appendingPathComponent("library.git").path
        store.perform("add") { try await $0.addRemote("library", url: path) }
        await wait("remote added") { store.remotes.contains("library") && store.busy == nil }
        store.remoteRequest = RemoteRequest(name: nil)
        await wait("sheet to add a remote") { mainWindow?.attachedSheet != nil }
        await capture("43-add-remote")
        store.remoteRequest = nil
        await wait("sheet is closed again") { mainWindow?.attachedSheet == nil }
        store.remoteRequest = RemoteRequest(name: "library")
        await wait("remote sheet") { mainWindow?.attachedSheet != nil }
        await capture("28-remote")
        func fields(_ view: NSView?) -> [NSTextField] {
            guard let view else { return [] }
            return ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap { fields($0) }
        }
        await wait("name of the remote is filled in") { fields(mainWindow?.attachedSheet?.contentView).contains { $0.stringValue == "library" } }
        if let field = fields(mainWindow?.attachedSheet?.contentView).first(where: { $0.stringValue == "library" }) {
            mainWindow?.attachedSheet?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
            field.currentEditor()?.insertText("books")
        } else { check(false, "name field") }
        try? await Task.sleep(nanoseconds: 300_000_000)
        pressReturn()
        await wait("remote renamed") { store.busy == nil && store.remotes.contains("books") && !store.remotes.contains("library") }
        store.perform("tag") { repo in
            try await repo.createTag("ui-tag", at: target)
            try await repo.pushTag("ui-tag", to: "books")
            try await repo.deleteTag("ui-tag", from: "books")
            try await repo.deleteTag("ui-tag")
        }
        await wait("tags") { store.busy == nil && !store.refs.contains { $0.name == "ui-tag" } }
        check(store.error == nil, "no error: \(store.error ?? "")")
    }

    private static func windows(_ store: RepoStore) async {
        check(TerminalApp.installed.first?.id == TerminalApp.defaultID && TerminalApp.current?.id == TerminalApp.defaultID, "Terminal is the default")
        UserDefaults.standard.set("not.installed", forKey: Preferences.Key.terminalApp)
        check(TerminalApp.current?.id == TerminalApp.defaultID, "Terminal replaces a removed app")
        UserDefaults.standard.removeObject(forKey: Preferences.Key.terminalApp)
        check(TerminalApp.arguments(for: "org.alacritty", folder: "/a b") == ["--working-directory", "/a b"], "folder as an argument")
        let preferences = host(PreferencesView(), L("Settings"))
        await capture("14-preferences", preferences)
        preferences.close()
        PluginStore.shared.plugins.forEach { PluginStore.shared.setEnabled($0, false) }
        try? FileManager.default.removeItem(at: PluginStore.directory)

        let parent = store.repo.root.deletingLastPathComponent()
        var finished: String?
        let clone = host(CloneView(parent: parent.path) { finished = $0 }, "Clone")
        try? await Task.sleep(nanoseconds: 300_000_000)
        func find(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(find) }
        if let field = clone.contentView.map(find)?.first {
            clone.makeFirstResponder(field)
            field.currentEditor()?.insertText(parent.appendingPathComponent("library.git").path)
        }
        await capture("15-clone", clone)
        let options = host(CloneView(parent: parent.path, showsOptions: true) { _ in }, "Clone")
        await capture("41-clone-options", options)
        options.close()
        if let width = clone.contentView?.bounds.width { await click(clone, NSPoint(x: width - 55, y: 40)) }
        await wait("cloned with the form", seconds: 15) { finished == parent.appendingPathComponent("library").path }
        clone.close()

        NSApp.appearance = NSAppearance(named: .aqua)
        store.section = .history
        await capture("16-light")
        NSApp.appearance = nil
    }

    private static func performMenuItem(_ title: String) -> Bool {
        func find(_ menu: NSMenu?) -> (NSMenu, Int)? {
            for (index, item) in (menu?.items ?? []).enumerated() {
                if item.title == title, item.submenu == nil, let menu { return (menu, index) }
                if let found = find(item.submenu) { return found }
            }
            return nil
        }
        guard let (menu, index) = find(NSApp.mainMenu) else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    private static func projects(_ store: RepoStore) async {
        let list = ProjectList.shared
        let parent = store.repo.root.deletingLastPathComponent()
        check(list.recent.contains(store.repo.root.path), "an opened repository is in the list")
        (list.recent + list.pinned).forEach(list.remove)
        let welcome = host(RootView(path: .constant(nil)).frame(width: 900, height: 560), "Magic")
        await capture("17-welcome", welcome)
        welcome.close()

        let paths = ["gone", "compass", "lantern", "harbor", "aurora"].map { parent.appendingPathComponent($0).path }
        paths.forEach(list.add)
        check(list.recent == paths.reversed(), "the latest project is first")
        list.setPinned(paths[2], true)
        check(performMenuItem(L("Show Projects")), "menu item")
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.title == L("Projects") } }
        await wait("the list opens in its own window") { window() != nil }
        await wait("the state of every project is read") { paths.allSatisfy { list.states[$0] != nil } }
        func summary(_ path: String) -> [Int] {
            guard case .ready(let summary) = list.states[path] else { return [] }
            return [summary.changes, summary.ahead, summary.behind]
        }
        check(list.states[paths[0]] == .missing, "a missing folder")
        check(summary(paths[1]) == [0, 0, 0] && summary(paths[2]) == [1, 0, 3] && summary(paths[3]) == [0, 2, 0], "changes, ahead and behind")
        await capture("18-projects", window())
        check(list.matches("DEVELOP").pinned == [paths[2]] && list.matches("DEVELOP").recent.isEmpty, "filter by branch")
        check(list.matches("harb").recent == [paths[3]], "filter by name")

        // Type a part of a name and press Return.
        func field(_ view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field($0) }.first
        }
        guard let window = window(), let field = field(window.contentView) else { check(false, "filter field"); return }
        window.makeFirstResponder(field)
        field.currentEditor()?.insertText("harb")
        await capture("19-filter", window)
        field.currentEditor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await wait("Return opens the project in a tab") { mainWindow?.tabbedWindows?.contains { $0.title == "harbor" } == true }
        await wait("the list is closed again") { !window.isVisible }
        check(list.recent.first == paths[3], "the opened project moves to the top")
        list.setPinned(paths[2], false)
        check(list.pinned.isEmpty && list.recent.contains(paths[2]), "unpinned")
        list.remove(paths[0])
        check(!list.recent.contains(paths[0]), "removed from the list")
    }
}
#endif
