import GitCore
import SwiftUI

enum StageAction {
    case stage, unstage

    var title: String { self == .stage ? L("Stage") : L("Unstage") }
    var allTitle: String { self == .stage ? L("Stage All") : L("Unstage All") }
    var selectedTitle: String { self == .stage ? L("Stage Selected") : L("Unstage Selected") }
    var hunkTitle: String { self == .stage ? L("Stage Hunk") : L("Unstage Hunk") }
    var linesTitle: String { self == .stage ? L("Stage Lines") : L("Unstage Lines") }
    var hint: String { self == .stage ? L("Select lines to stage only those") : L("Select lines to unstage only those") }
}

struct DiffPane: View {
    let diff: FileDiff?
    let action: StageAction?
    /// `nil` if nothing can be discarded.
    var onDiscard: ((Set<LineRef>) -> Void)?
    let onApply: (Set<LineRef>) -> Void
    @State private var selection: Set<LineRef> = []

    var body: some View {
        VStack(spacing: 0) {
            if let diff {
                if let action, !diff.hunks.isEmpty {
                    let changed = selection.intersection(diff.changedLines)
                    HStack {
                        Text(changed.isEmpty ? action.hint : L("Changed lines selected: \(changed.count)"))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        if let onDiscard { Button("Discard Lines…") { onDiscard(changed) }.disabled(changed.isEmpty) }
                        Button(action.linesTitle) { onApply(changed) }.disabled(changed.isEmpty)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    Divider()
                }
                if diff.hunks.isEmpty {
                    placeholder(diff.isBinary ? L("Binary file, no diff to show") : diff.header.isEmpty ? L("No differences") : L("Contents unchanged") + "\n\n" + diff.header.dropFirst().joined(separator: "\n"))
                } else {
                    DiffTable(diff: diff, actionTitle: action?.hunkTitle, selection: $selection, onApply: onApply, onDiscard: onDiscard)
                }
            } else {
                placeholder(L("Select a file to see its diff"))
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
