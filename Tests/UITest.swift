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
        print(condition ? "ok   \(name)" : "FAIL \(name)")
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

    private static func windows(_ store: RepoStore) async {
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
        if let size = clone.contentView?.bounds.size {
            // The button in the lower right corner. The release is queued first, as pressing blocks until it arrives.
            let point = NSPoint(x: size.width - 55, y: 40)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: clone.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        await wait("cloned with the form", seconds: 15) { finished == parent.appendingPathComponent("library").path }
        clone.close()

        NSApp.appearance = NSAppearance(named: .aqua)
        store.section = .history
        await capture("16-light")
        NSApp.appearance = nil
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
        func find(_ title: String, _ menu: NSMenu?) -> (NSMenu, Int)? {
            for (index, item) in (menu?.items ?? []).enumerated() {
                if item.title == title, item.submenu == nil, let menu { return (menu, index) }
                if let found = find(title, item.submenu) { return found }
            }
            return nil
        }
        if let (menu, index) = find(L("Show Projects"), NSApp.mainMenu) { menu.performActionForItem(at: index) } else { check(false, "menu item") }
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
