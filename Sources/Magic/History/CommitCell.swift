import AppKit
import GitCore
import SwiftUI

final class CenteredTextCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, tooltip: String? = nil, monospaced: Bool = false) {
        label.stringValue = text
        label.toolTip = tooltip ?? text
        label.font = monospaced ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
    }
}

/// Draws graph, ref badges and subject in one view, which is cheaper to scroll than a stack of subviews.
final class CommitCell: NSTableCellView {
    private static let laneWidth: CGFloat = 14
    /// More lanes would push the subject out of view.
    private static let maxLanes = 16
    private static let colors: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPink, .systemPurple,
                                            .systemTeal, .systemRed, .systemYellow, .systemIndigo, .systemBrown]
    private var row: HistoryRow?
    private var refs: [GitRef] = []
    private var isHead = false
    private var showsGraph = true

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func configure(row: HistoryRow, refs: [GitRef], isHead: Bool, showsGraph: Bool) {
        self.row = row
        self.refs = refs
        self.isHead = isHead
        self.showsGraph = showsGraph
        toolTip = row.commit.subject
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(([row.commit.subject] + refs.map(\.name)).joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let emphasized = backgroundStyle == .emphasized
        var x: CGFloat = 4
        if showsGraph {
            drawGraph(row.graph, emphasized: emphasized)
            x = CGFloat(min(row.graph.laneCount, Self.maxLanes)) * Self.laneWidth + 8
        }
        for ref in refs {
            if x > bounds.width - 120 { break }
            x = drawBadge(ref, at: x, emphasized: emphasized) + 5
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: 13, weight: isHead ? .semibold : .regular)
        let color: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        let height = ceil(font.ascender - font.descender)
        (row.commit.subject as NSString).draw(
            with: NSRect(x: x, y: (bounds.height - height) / 2, width: max(0, bounds.width - x), height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    private func drawGraph(_ graph: GraphRow, emphasized: Bool) {
        func center(_ lane: Int) -> CGFloat { CGFloat(lane) * Self.laneWidth + Self.laneWidth / 2 + 2 }
        func color(_ index: Int) -> NSColor { emphasized ? .white : Self.colors[index % Self.colors.count] }
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: 0, y: 0, width: CGFloat(Self.maxLanes) * Self.laneWidth + 4, height: bounds.height).clip()
        let node = NSPoint(x: center(graph.lane), y: bounds.midY)
        for edge in graph.edges where edge.lane <= Self.maxLanes || graph.lane <= Self.maxLanes {
            let x = center(Int(edge.lane))
            let path = NSBezierPath()
            path.lineWidth = 1.8
            switch edge.kind {
            case .through:
                path.move(to: NSPoint(x: x, y: 0))
                path.line(to: NSPoint(x: x, y: bounds.height))
            case .incoming:
                path.move(to: NSPoint(x: x, y: 0))
                path.curve(to: node, controlPoint1: NSPoint(x: x, y: node.y * 0.7), controlPoint2: NSPoint(x: x, y: node.y))
            case .outgoing:
                path.move(to: node)
                path.curve(to: NSPoint(x: x, y: bounds.height), controlPoint1: NSPoint(x: x, y: node.y),
                           controlPoint2: NSPoint(x: x, y: node.y * 1.3))
            }
            color(Int(edge.color)).setStroke()
            path.stroke()
        }
        let radius: CGFloat = isHead ? 5 : 4
        let dot = NSBezierPath(ovalIn: NSRect(x: node.x - radius, y: node.y - radius, width: radius * 2, height: radius * 2))
        color(graph.color).setFill()
        dot.fill()
        if isHead {
            NSColor.textBackgroundColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: node.x - 2, y: node.y - 2, width: 4, height: 4)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBadge(_ ref: GitRef, at x: CGFloat, emphasized: Bool) -> CGFloat {
        let tint: NSColor
        switch ref.kind {
        case .branch: tint = .systemGreen
        case .remote: tint = .systemBlue
        case .tag: tint = .systemOrange
        }
        let font = NSFont.systemFont(ofSize: 11, weight: ref.isHead ? .bold : .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let text = (ref.isHead ? "✓ " : "") + ref.name as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph,
            .foregroundColor: emphasized ? NSColor.white : NSColor.labelColor,
        ]
        let width = min(ceil(text.size(withAttributes: attributes).width) + 12, 190)
        let rect = NSRect(x: x, y: (bounds.height - 17) / 2, width: width, height: 17)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        (emphasized ? NSColor.white.withAlphaComponent(0.25) : tint.withAlphaComponent(ref.isHead ? 0.4 : 0.2)).setFill()
        shape.fill()
        text.draw(in: rect.insetBy(dx: 6, dy: 1.5), withAttributes: attributes)
        return rect.maxX
    }
}
