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
        await wait("pushed") { store.status.ahead == 0 && store.busy == nil }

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

        let welcome = host(RootView(path: .constant(nil)).frame(width: 900, height: 560), "Magic")
        await capture("16-welcome", welcome)
        welcome.close()

        NSApp.appearance = NSAppearance(named: .aqua)
        store.section = .history
        await capture("17-light")
    }
}
#endif
