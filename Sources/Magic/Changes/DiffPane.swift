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
    @AppStorage(Preferences.Key.splitsDiff) private var isSplit = false
    @AppStorage(Preferences.Key.ignoresSpace) private var ignoresSpace = false

    var body: some View {
        VStack(spacing: 0) {
            if let diff {
                HStack {
                    if let action, !diff.hunks.isEmpty {
                        if diff.ignoresSpace {
                            Text("Show white space to stage parts of the file").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                        } else {
                            let changed = selection.intersection(diff.changedLines)
                            Text(changed.isEmpty ? action.hint : L("Changed lines selected: \(changed.count)"))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            if let onDiscard { Button("Discard Lines…") { onDiscard(changed) }.disabled(changed.isEmpty) }
                            Button(action.linesTitle) { onApply(changed) }.disabled(changed.isEmpty)
                        }
                    } else { Spacer() }
                    Toggle(isOn: $ignoresSpace) { Label("Ignore White Space", systemImage: "space") }.help("Ignore changes of white space")
                    Toggle(isOn: $isSplit) { Label("Side by Side", systemImage: "rectangle.split.2x1") }.help("Show both versions side by side")
                }
                .toggleStyle(.button).labelStyle(.iconOnly)
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
                if let images = diff.images {
                    ImageDiffView(images: images)
                } else if diff.hunks.isEmpty {
                    placeholder(diff.ignoresSpace && diff.header.isEmpty ? L("Only white space has changed") : diff.isBinary ? L("Binary file, no diff to show") : diff.header.isEmpty ? L("No differences") : L("Contents unchanged") + "\n\n" + diff.header.dropFirst().joined(separator: "\n"))
                } else {
                    DiffTable(diff: diff, isSplit: isSplit, actionTitle: diff.ignoresSpace ? nil : action?.hunkTitle, selection: $selection, onApply: onApply,
                              onDiscard: diff.ignoresSpace ? nil : onDiscard)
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
