import AppKit
import GitCore
import SwiftUI

/// Shows a diff with one table row per line, so that huge files stay responsive and lines can be selected for staging.
struct DiffTable: NSViewRepresentable {
    let diff: FileDiff
    /// Both versions next to each other.
    let isSplit: Bool
    /// Title of the button in each hunk header, `nil` if the diff is read-only.
    let actionTitle: String?
    @Binding var selection: Set<LineRef>
    let onApply: (Set<LineRef>) -> Void
    let onDiscard: ((Set<LineRef>) -> Void)?
    @AppStorage(Preferences.Key.diffFontSize) private var fontSize = Preferences.defaultDiffFontSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = CopyingTableView()
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 18
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line")))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel(L("Diff"))
        table.textForCopy = { [weak coordinator = context.coordinator] in coordinator?.copyText($0) ?? "" }
        context.coordinator.table = table
        table.onScrollSideways = { [weak coordinator = context.coordinator] in coordinator?.scrollSideways($0) }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.fitWidth), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        enum Row { case hunk(Int), line(LineRef), pair(Int, LinePair) }
        weak var table: NSTableView?
        private var parent: DiffTable?
        private var rows: [Row] = []
        /// The line replaced by a line, or replacing it, for each hunk shown so far.
        private var partners: [Int: [Int: Int]] = [:]
        /// Of both sides, which are scrolled together.
        private var offset: CGFloat = 0
        private var longest: CGFloat = 0

        @objc func fitWidth() {
            guard parent?.isSplit == true, let table, let width = table.enclosingScrollView?.contentSize.width, table.tableColumns[0].width != width else { return }
            table.tableColumns[0].width = width
            scrollSideways(0)
        }

        func scrollSideways(_ delta: CGFloat) {
            guard let table else { return }
            let new = min(max(offset - delta, 0), max(longest - table.tableColumns[0].width / 2, 0))
            guard new != offset else { return }
            offset = new
            table.enumerateAvailableRowViews { row, _ in
                if row.numberOfColumns > 0, let cell = row.view(atColumn: 0) as? DiffCell { cell.offset = new }
            }
        }

        private func partner(of ref: LineRef) -> DiffLine? {
            guard let hunk = parent?.diff.hunks[ref.hunk] else { return nil }
            if partners[ref.hunk] == nil {
                var found: [Int: Int] = [:]
                for pair in hunk.pairs { if let old = pair.old, let new = pair.new, old != new { found[old] = new; found[new] = old } }
                partners[ref.hunk] = found
            }
            return partners[ref.hunk]?[ref.line].map { hunk.lines[$0] }
        }

        func update(_ new: DiffTable) {
            DiffCell.updateFont(size: new.fontSize)
            let isSplit = new.isSplit
            let changed = parent?.isSplit != isSplit || parent?.fontSize != new.fontSize || parent?.diff != new.diff || parent?.actionTitle != new.actionTitle
                || (parent?.onDiscard == nil) != (new.onDiscard == nil)
            parent = new
            guard changed, let table else { return }
            table.rowHeight = max(DiffCell.rowHeight, 18)
            rows = []
            partners = [:]
            offset = 0
            var widest = 0
            for (h, hunk) in new.diff.hunks.enumerated() {
                rows.append(.hunk(h))
                if isSplit { rows += hunk.pairs.map { .pair(h, $0) } }
                for (l, line) in hunk.lines.enumerated() {
                    if !isSplit { rows.append(.line(LineRef(hunk: h, line: l))) }
                    widest = max(widest, line.text.utf8.count + line.text.utf8.lazy.filter { $0 == 9 }.count * 3)
                }
            }
            let width = DiffCell.gutter + CGFloat(min(widest, DiffCell.maxCharacters) + 4) * DiffCell.characterWidth
            longest = DiffCell.sideGutter + CGFloat(min(widest, DiffCell.maxCharacters) + 4) * DiffCell.characterWidth
            let visible = table.enclosingScrollView?.contentSize.width ?? 0
            table.enclosingScrollView?.hasHorizontalScroller = !isSplit
            table.tableColumns[0].width = isSplit ? visible : max(width, visible, 900)
            table.reloadData()
            table.deselectAll(nil)
            table.scroll(.zero)
        }

        func copyText(_ indexes: IndexSet) -> String {
            indexes.compactMap { index in
                guard rows.indices.contains(index) else { return nil }
                switch rows[index] {
                case .hunk: return nil
                case .line(let ref): return parent?.diff.hunks[ref.hunk].lines[ref.line].text
                case .pair(let h, let pair): return (pair.new ?? pair.old).flatMap { parent?.diff.hunks[h].lines[$0].text }
                }
            }.joined(separator: "\n")
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard let parent, rows.indices.contains(index) else { return nil }
            switch rows[index] {
            case .hunk(let h):
                let id = NSUserInterfaceItemIdentifier("hunk")
                let cell = table.makeView(withIdentifier: id, owner: nil) as? HunkCell ?? HunkCell()
                cell.identifier = id
                let hunk = parent.diff.hunks[h]
                let lines = Set(hunk.lines.indices.map { LineRef(hunk: h, line: $0) })
                cell.configure(hunk.header, action: parent.actionTitle, handler: { parent.onApply(lines) },
                               discard: parent.onDiscard.map { discard in { discard(lines) } })
                return cell
            case .line(let ref):
                let id = NSUserInterfaceItemIdentifier("line")
                let cell = table.makeView(withIdentifier: id, owner: nil) as? DiffCell ?? DiffCell()
                cell.identifier = id
                cell.show(parent.diff.hunks[ref.hunk].lines[ref.line], replacing: partner(of: ref))
                return cell
            case .pair(let h, let pair):
                let id = NSUserInterfaceItemIdentifier("line")
                let cell = table.makeView(withIdentifier: id, owner: nil) as? DiffCell ?? DiffCell()
                cell.identifier = id
                let lines = parent.diff.hunks[h].lines
                cell.show(old: pair.old.map { lines[$0] }, new: pair.new.map { lines[$0] }, offset: offset)
                return cell
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .hunk = rows[row] { return false }
            return true
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, let parent else { return }
            let selected: [LineRef] = table.selectedRowIndexes.flatMap { index -> [LineRef] in
                guard rows.indices.contains(index) else { return [] }
                switch rows[index] {
                case .hunk: return []
                case .line(let ref): return [ref]
                case .pair(let h, let pair): return [pair.old, pair.new].compactMap { $0.map { LineRef(hunk: h, line: $0) } }
                }
            }
            // Also called from within updateNSView, where the state must not be modified.
            DispatchQueue.main.async { parent.selection = Set(selected) }
        }
    }
}

final class CopyingTableView: NSTableView {
    var textForCopy: ((IndexSet) -> String)?
    /// For a view as wide as its window, whose sides scroll on their own.
    var onScrollSideways: ((CGFloat) -> Void)?
    override func scrollWheel(with event: NSEvent) {
        if enclosingScrollView?.hasHorizontalScroller == false, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            onScrollSideways?(event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10)
        } else { super.scrollWheel(with: event) }
    }
    @objc func copy(_ sender: Any?) { copyToPasteboard(textForCopy?(selectedRowIndexes) ?? "") }
}

final class HunkCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let discardButton = NSButton(title: L("Discard Hunk…"), target: nil, action: nil)
    private var action: (() -> Void)?
    private var discard: (() -> Void)?

    init() {
        super.init(frame: .zero)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        for button in [button, discardButton] {
            button.bezelStyle = .inline
            button.controlSize = .small
            button.target = self
        }
        button.action = #selector(run)
        discardButton.action = #selector(runDiscard)
        let stack = NSStackView(views: [button, discardButton, label])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(_ text: String, action title: String?, handler: @escaping () -> Void, discard: (() -> Void)?) {
        label.stringValue = text
        button.isHidden = title == nil
        button.title = title ?? ""
        action = handler
        discardButton.isHidden = discard == nil
        self.discard = discard
    }
    @objc private func run() { action?() }
    @objc private func runDiscard() { discard?() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        bounds.fill()
    }
}

final class DiffCell: NSTableCellView {
    /// Replaced when the size in the settings changes.
    private(set) static var font = NSFont.monospacedSystemFont(ofSize: Preferences.diffFontSize, weight: .regular)
    static var characterWidth: CGFloat { ("0" as NSString).size(withAttributes: [.font: font]).width }
    static var rowHeight: CGFloat { ceil(font.ascender - font.descender) + 3 }
    static func updateFont(size: Double) {
        if font.pointSize != size { font = .monospacedSystemFont(ofSize: size, weight: .regular) }
    }
    static let numberWidth: CGFloat = 46
    static let gutter: CGFloat = numberWidth * 2 + 22
    /// Minified files have lines too long to lay out.
    static let maxCharacters = 3000
    private static let numbers = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    /// Left of the text on each side of a split view.
    static let sideGutter: CGFloat = numberWidth + 20

    private struct Part { let line: DiffLine, text: String, changes: [Range<Int>] }
    private var parts: [Part?] = []
    private var isSplit = false
    var offset: CGFloat = 0 { didSet { if offset != oldValue { needsDisplay = true } } }

    /// - Parameter other: The line which has replaced this one, or was replaced by it.
    func show(_ line: DiffLine, replacing other: DiffLine?) {
        let text = Self.visible(line.text)
        var changes: [Range<Int>] = []
        if let other, line.kind == .added { changes = LineChanges.between(Self.visible(other.text), text).new }
        if let other, line.kind == .removed { changes = LineChanges.between(text, Self.visible(other.text)).old }
        parts = [Part(line: line, text: text, changes: changes)]
        isSplit = false
        offset = 0
        describe(Self.description(line))
    }

    func show(old: DiffLine?, new: DiffLine?, offset: CGFloat) {
        let a = old.map { Self.visible($0.text) }, b = new.map { Self.visible($0.text) }
        var changes: (old: [Range<Int>], new: [Range<Int>]) = ([], [])
        if let a, let b, old?.kind == .removed, new?.kind == .added { changes = LineChanges.between(a, b) }
        parts = [old.map { Part(line: $0, text: a ?? "", changes: changes.old) }, new.map { Part(line: $0, text: b ?? "", changes: changes.new) }]
        isSplit = true
        self.offset = offset
        describe(old == new ? old.map(Self.description) ?? "" : [old, new].compactMap { $0.map(Self.description) }.joined(separator: "\n"))
    }

    private func describe(_ text: String) {
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        needsDisplay = true
    }
    private static func description(_ line: DiffLine) -> String {
        (line.kind == .added ? L("Added: ") : line.kind == .removed ? L("Removed: ") : "") + line.text
    }
    private static func visible(_ text: String) -> String {
        text.prefix(maxCharacters).replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "\r", with: "␍")
    }

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if isSplit { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSplit else {
            if let part = parts.first ?? nil { draw(part, in: bounds, numbers: [part.line.oldNumber, part.line.newNumber], offset: 0) }
            return
        }
        let half = floor(bounds.width / 2)
        for (i, part) in parts.enumerated() {
            let area = NSRect(x: i == 0 ? 0 : half + 1, y: 0, width: i == 0 ? half : bounds.width - half - 1, height: bounds.height)
            guard let part else {
                NSColor.quaternaryLabelColor.withAlphaComponent(0.06).setFill()
                area.fill()
                continue
            }
            draw(part, in: area, numbers: [i == 0 ? part.line.oldNumber : part.line.newNumber], offset: offset)
        }
        NSColor.separatorColor.setFill()
        NSRect(x: half, y: 0, width: 1, height: bounds.height).fill()
    }

    private func draw(_ part: Part, in area: NSRect, numbers: [Int?], offset: CGFloat) {
        let selected = (superview as? NSTableRowView)?.isSelected ?? false
        let marker: String
        var tint: NSColor?
        switch part.line.kind {
        case .added: marker = "+"; tint = .systemGreen
        case .removed: marker = "-"; tint = .systemRed
        case .context: marker = " "
        case .noNewline: marker = "\\"
        }
        if !selected, let tint {
            tint.withAlphaComponent(0.16).setFill()
            area.fill()
        }
        let emphasized = backgroundStyle == .emphasized
        let textColor: NSColor = emphasized ? .alternateSelectedControlTextColor : part.line.kind == .noNewline ? .tertiaryLabelColor : .labelColor
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        let numberStyle: [NSAttributedString.Key: Any] = [
            .font: Self.numbers, .paragraphStyle: right,
            .foregroundColor: emphasized ? NSColor.alternateSelectedControlTextColor : NSColor.tertiaryLabelColor,
        ]
        for (i, number) in numbers.enumerated() {
            guard let number else { continue }
            ("\(number)" as NSString).draw(in: NSRect(x: area.minX + CGFloat(i) * Self.numberWidth, y: 3, width: Self.numberWidth - 6, height: 14),
                                           withAttributes: numberStyle)
        }
        let style: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: textColor]
        let left = area.minX + CGFloat(numbers.count) * Self.numberWidth + 6
        (marker as NSString).draw(at: NSPoint(x: left, y: 1.5), withAttributes: style)
        let text = NSMutableAttributedString(string: part.text, attributes: style)
        if let tint {
            for range in part.changes { text.addAttribute(.backgroundColor, value: tint.withAlphaComponent(0.42), range: NSRange(range)) }
        }
        let start = left + (isSplit ? 14 : 16)
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: start, y: 0, width: max(area.maxX - start, 0), height: area.height).clip()
        text.draw(at: NSPoint(x: start - offset, y: 1.5))
        NSGraphicsContext.restoreGraphicsState()
    }
}
