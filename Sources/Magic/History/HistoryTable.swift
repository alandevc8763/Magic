import AppKit
import GitCore
import SwiftUI

/// The commit graph. An NSTableView only creates views for visible rows, which keeps scrolling independent of the history size.
struct HistoryTable: NSViewRepresentable {
    @ObservedObject var store: RepoStore

    func makeCoordinator() -> Coordinator { Coordinator(store) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .fullWidth
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        for (id, title, width, minimum) in [("subject", L("Commit"), 560.0, 200.0), ("author", L("Author"), 130, 60),
                                            ("date", L("Date"), 130, 60), ("id", "SHA", 76, 60)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = minimum
            table.addTableColumn(column)
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        table.menu = menu
        table.setAccessibilityLabel(L("Commit History"))
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        let store: RepoStore
        weak var table: NSTableView?
        private var rows: [HistoryRow] = []
        private var indexByID: [ObjectID: Int] = [:]
        private var version = -1
        private var refs: [ObjectID: [GitRef]] = [:]
        private var head: ObjectID?
        private var shownSelection: ObjectID?
        private var isUpdating = false
        private var showsGraph = true
        private let dates: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .short
            f.timeStyle = .short
            return f
        }()

        init(_ store: RepoStore) { self.store = store }

        func update() {
            guard let table else { return }
            isUpdating = true
            defer { isUpdating = false }
            if version != store.rowsVersion {
                version = store.rowsVersion
                let old = rows.count
                let new = store.matches ?? store.rows
                let appended = store.matches == nil && showsGraph && old > 0 && new.count >= old
                    && new[0].id == rows[0].id && new[old - 1].id == rows[old - 1].id
                rows = new
                showsGraph = store.matches == nil
                if appended {
                    for i in old..<new.count { indexByID[new[i].id] = i }
                    table.noteNumberOfRowsChanged()
                } else {
                    indexByID = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1.id, $0) })
                    table.reloadData()
                    shownSelection = nil
                }
            }
            if refs != store.refsByCommit || head != store.status.head {
                refs = store.refsByCommit
                head = store.status.head
                table.reloadData(forRowIndexes: IndexSet(integersIn: Range(table.rows(in: table.visibleRect)) ?? 0..<0),
                                 columnIndexes: IndexSet(integer: 0))
            }
            if let selected = store.selectedCommit, selected != shownSelection, let row = indexByID[selected] {
                shownSelection = selected
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if !table.rows(in: table.visibleRect).contains(row) {
                    table.scrollRowToVisible(max(0, row - 5))
                    table.scrollRowToVisible(min(rows.count - 1, row + 5))
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard let column, rows.indices.contains(index) else { return nil }
            let row = rows[index]
            if column.identifier.rawValue == "subject" {
                let view = table.makeView(withIdentifier: column.identifier, owner: nil) as? CommitCell ?? CommitCell()
                view.identifier = column.identifier
                view.configure(row: row, refs: refs[row.id] ?? [], isHead: row.id == head, showsGraph: showsGraph)
                return view
            }
            let field = table.makeView(withIdentifier: column.identifier, owner: nil) as? CenteredTextCell ?? CenteredTextCell()
            field.identifier = column.identifier
            switch column.identifier.rawValue {
            case "author":
                field.set(row.commit.author, tooltip: row.commit.email)
            case "date":
                field.set(dates.string(from: row.commit.date), monospaced: true)
            default:
                field.set(row.commit.id.short, tooltip: row.commit.id.description, monospaced: true)
            }
            return field
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table, rows.indices.contains(table.selectedRow) else { return }
            shownSelection = rows[table.selectedRow].id
            store.selectedCommit = shownSelection
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, rows.indices.contains(table.clickedRow) else { return }
            let commit = rows[table.clickedRow].commit
            let id = commit.id, store = store
            let idle = store.busy == nil
            let refs = refs[id] ?? []
            for ref in refs where ref.kind == .branch && !ref.isHead {
                menu.addItem(ClosureMenuItem(L("Switch to “\(ref.name)”"), enabled: idle) {
                    store.perform(L("Switch Branch")) { try await $0.switchTo(branch: ref.name) }
                })
            }
            for ref in refs where ref.kind != .tag && !ref.isHead {
                menu.addItem(ClosureMenuItem(L("Merge “\(ref.name)” into Current Branch"), enabled: idle) {
                    store.perform(L("Merge")) { try await $0.merge(ref.name) }
                })
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(L("Create Branch Here…"), enabled: idle) { store.newBranch(at: id) })
            menu.addItem(ClosureMenuItem(L("Create Tag Here…"), enabled: idle) { store.newTag(at: id) })
            menu.addItem(ClosureMenuItem(L("Check Out This Commit (Detached HEAD)…"), enabled: idle) {
                store.confirm(L("Check out \(id.short)?"), L("HEAD leaves the current branch. Later commits are only kept if you create a branch for them."), button: L("Check Out")) {
                    try await $0.detach(at: id)
                }
            })
            if let branch = store.status.branch, id != store.status.head {
                menu.addItem(ClosureMenuItem(L("Reset “\(branch)” to Here…"), enabled: idle && store.operation == nil) {
                    store.resetRequest = ResetRequest(branch: branch, commit: id, subject: commit.subject)
                })
            }
            menu.addItem(.separator())
            let isMerge = commit.parents.count > 1
            menu.addItem(ClosureMenuItem(L("Cherry-Pick onto Current Branch"), enabled: idle && !isMerge) {
                store.perform("Cherry-pick") { try await $0.cherryPick(id) }
            })
            menu.addItem(ClosureMenuItem(L("Revert Commit"), enabled: idle && !isMerge) {
                store.perform("Revert") { try await $0.revert(id) }
            })
            menu.addItem(ClosureMenuItem(L("Interactive Rebase from Here…"), enabled: idle && !isMerge && store.operation == nil) { store.startRebase(from: id) })
            let plugins = PluginStore.shared.active(for: .commit)
            if !plugins.isEmpty {
                menu.addItem(.separator())
                for plugin in plugins {
                    menu.addItem(ClosureMenuItem(plugin.manifest.name, enabled: idle) { store.run(plugin, commit: id) })
                }
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(L("Copy SHA")) { copyToPasteboard(id.description) })
            menu.addItem(ClosureMenuItem(L("Copy Subject")) { copyToPasteboard(commit.subject) })
        }
    }
}
