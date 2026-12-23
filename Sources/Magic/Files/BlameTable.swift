import AppKit
import GitCore
import SwiftUI

struct BlameTable: NSViewRepresentable {
    let blame: Blame?
    @Binding var selection: Int?
    @AppStorage(Preferences.Key.diffFontSize) private var fontSize = Preferences.defaultDiffFontSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = CopyingTableView()
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 18
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line")))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Blame")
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
        weak var table: NSTableView?
        private var parent: BlameTable?
        private var range = 0...1

        func update(_ new: BlameTable) {
            DiffCell.updateFont(size: new.fontSize)
            let changed = parent?.fontSize != new.fontSize || parent?.blame != new.blame
            parent = new
            guard changed, let table else { return }
            table.rowHeight = max(DiffCell.rowHeight, 18)
            let times = new.blame?.commits.filter { !$0.isUncommitted }.map(\.time) ?? []
            range = (times.min() ?? 0)...max(times.max() ?? 1, (times.min() ?? 0) + 1)
            let widest = new.blame?.lines.lazy.map { $0.text.utf8.count }.max() ?? 0
            table.tableColumns[0].width = max(BlameCell.gutter + CGFloat(min(widest, DiffCell.maxCharacters) + 4) * DiffCell.characterWidth, 1200)
            table.reloadData()
        }

        func copyText(_ indexes: IndexSet) -> String {
            indexes.compactMap { parent?.blame?.lines[$0].text }.joined(separator: "\n")
        }

        func numberOfRows(in tableView: NSTableView) -> Int { parent?.blame?.lines.count ?? 0 }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let blame = parent?.blame, blame.lines.indices.contains(row) else { return nil }
            let id = NSUserInterfaceItemIdentifier("blame")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? BlameCell ?? BlameCell()
            cell.identifier = id
            let line = blame.lines[row], commit = blame.commits[line.commit]
            let age = commit.isUncommitted ? 1 : Double(commit.time - range.lowerBound) / Double(range.upperBound - range.lowerBound)
            cell.configure(line: line, commit: commit, number: row + 1, age: age,
                           startsGroup: row == 0 || blame.lines[row - 1].commit != line.commit)
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, let parent else { return }
            let row = table.selectedRow
            DispatchQueue.main.async { parent.selection = row < 0 ? nil : row }
        }
    }
}

final class BlameCell: NSTableCellView {
    static let gutter: CGFloat = 330
    private static let info = NSFont.systemFont(ofSize: 11)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()
    private var line: Blame.Line?
    private var commit: BlameCommit?
    private var number = 0, age = 0.0, startsGroup = false

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func configure(line: Blame.Line, commit: BlameCommit, number: Int, age: Double, startsGroup: Bool) {
        (self.line, self.commit, self.number, self.age, self.startsGroup) = (line, commit, number, age, startsGroup)
        toolTip = commit.isUncommitted ? L("Not committed") : "\(commit.summary)\n\(commit.author)"
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L("Line \(number), \(commit.isUncommitted ? L("Not committed") : commit.author): \(line.text)"))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let commit else { return }
        let emphasized = backgroundStyle == .emphasized
        // Recent changes stand out.
        (commit.isUncommitted ? NSColor.systemOrange : NSColor.systemBlue.withAlphaComponent(0.12 + 0.88 * age)).setFill()
        NSRect(x: 0, y: 0, width: 4, height: bounds.height).fill()
        let primary: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        if startsGroup {
            NSColor.separatorColor.setFill()
            NSRect(x: 4, y: 0, width: bounds.width, height: 0.5).fill()
            let truncating = NSMutableParagraphStyle()
            truncating.lineBreakMode = .byTruncatingTail
            let style: [NSAttributedString.Key: Any] = [.font: Self.info, .foregroundColor: secondary, .paragraphStyle: truncating]
            if commit.isUncommitted {
                (L("Not committed") as NSString).draw(in: NSRect(x: 10, y: 2, width: 120, height: 15), withAttributes: style)
            } else {
                (commit.author as NSString).draw(in: NSRect(x: 10, y: 2, width: 126, height: 15), withAttributes: style)
                let digits: [NSAttributedString.Key: Any] = [.font: Self.digits, .foregroundColor: secondary]
                (Self.dates.string(from: commit.date) as NSString).draw(at: NSPoint(x: 142, y: 3), withAttributes: digits)
                (commit.id.short as NSString).draw(at: NSPoint(x: 212, y: 3), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular), .foregroundColor: secondary])
            }
        }
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        ("\(number)" as NSString).draw(in: NSRect(x: 270, y: 3, width: 48, height: 14),
                                       withAttributes: [.font: Self.digits, .foregroundColor: secondary, .paragraphStyle: right])
        let text = line.text.prefix(DiffCell.maxCharacters).replacingOccurrences(of: "\t", with: "    ")
        (text as NSString).draw(at: NSPoint(x: Self.gutter, y: 1.5), withAttributes: [.font: DiffCell.font, .foregroundColor: primary])
    }
}
