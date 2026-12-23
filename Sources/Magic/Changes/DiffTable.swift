import AppKit
import GitCore
import SwiftUI

/// Shows a diff with one table row per line, so that huge files stay responsive and lines can be selected for staging.
struct DiffTable: NSViewRepresentable {
    let diff: FileDiff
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
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        enum Row { case hunk(Int), line(LineRef) }
        weak var table: NSTableView?
        private var parent: DiffTable?
        private var rows: [Row] = []

        func update(_ new: DiffTable) {
            DiffCell.updateFont(size: new.fontSize)
            let changed = parent?.fontSize != new.fontSize || parent?.diff != new.diff || parent?.actionTitle != new.actionTitle
                || (parent?.onDiscard == nil) != (new.onDiscard == nil)
            parent = new
            guard changed, let table else { return }
            table.rowHeight = max(DiffCell.rowHeight, 18)
            rows = []
            var widest = 0
            for (h, hunk) in new.diff.hunks.enumerated() {
                rows.append(.hunk(h))
                for (l, line) in hunk.lines.enumerated() {
                    rows.append(.line(LineRef(hunk: h, line: l)))
                    widest = max(widest, line.text.utf8.count + line.text.utf8.lazy.filter { $0 == 9 }.count * 3)
                }
            }
            let width = DiffCell.gutter + CGFloat(min(widest, DiffCell.maxCharacters) + 4) * DiffCell.characterWidth
            table.tableColumns[0].width = max(width, table.enclosingScrollView?.contentSize.width ?? 0, 900)
            table.reloadData()
            table.deselectAll(nil)
            table.scroll(.zero)
        }

        func copyText(_ indexes: IndexSet) -> String {
            indexes.compactMap { index in
                guard rows.indices.contains(index), case .line(let ref) = rows[index] else { return nil }
                return parent?.diff.hunks[ref.hunk].lines[ref.line].text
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
                cell.line = parent.diff.hunks[ref.hunk].lines[ref.line]
                return cell
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .line = rows[row] { return true }
            return false
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, let parent else { return }
            let selected: [LineRef] = table.selectedRowIndexes.compactMap {
                if rows.indices.contains($0), case .line(let ref) = rows[$0] { return ref }
                return nil
            }
            // Also called from within updateNSView, where the state must not be modified.
            DispatchQueue.main.async { parent.selection = Set(selected) }
        }
    }
}

final class CopyingTableView: NSTableView {
    var textForCopy: ((IndexSet) -> String)?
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

    var line: DiffLine? {
        didSet {
            guard let line else { return }
            let kind = line.kind == .added ? L("Added: ") : line.kind == .removed ? L("Removed: ") : ""
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(kind + line.text)
            needsDisplay = true
        }
    }
    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let line else { return }
        let selected = (superview as? NSTableRowView)?.isSelected ?? false
        let marker: String
        var tint: NSColor?
        switch line.kind {
        case .added: marker = "+"; tint = .systemGreen
        case .removed: marker = "-"; tint = .systemRed
        case .context: marker = " "
        case .noNewline: marker = "\\"
        }
        if !selected, let tint {
            tint.withAlphaComponent(0.16).setFill()
            bounds.fill()
        }
        let emphasized = backgroundStyle == .emphasized
        let textColor: NSColor = emphasized ? .alternateSelectedControlTextColor : line.kind == .noNewline ? .tertiaryLabelColor : .labelColor
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        let numberStyle: [NSAttributedString.Key: Any] = [
            .font: Self.numbers, .paragraphStyle: right,
            .foregroundColor: emphasized ? NSColor.alternateSelectedControlTextColor : NSColor.tertiaryLabelColor,
        ]
        for (i, number) in [line.oldNumber, line.newNumber].enumerated() {
            guard let number else { continue }
            ("\(number)" as NSString).draw(in: NSRect(x: CGFloat(i) * Self.numberWidth, y: 3, width: Self.numberWidth - 6, height: 14),
                                           withAttributes: numberStyle)
        }
        let style: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: textColor]
        (marker as NSString).draw(at: NSPoint(x: Self.numberWidth * 2 + 6, y: 1.5), withAttributes: style)
        let text = line.text.prefix(Self.maxCharacters)
            .replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "\r", with: "␍")
        (text as NSString).draw(at: NSPoint(x: Self.gutter, y: 1.5), withAttributes: style)
    }
}
