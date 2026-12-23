import GitCore
import SwiftUI

struct RebasePlan: Identifiable {
    let id = UUID()
    let first: ObjectID
    let steps: [RebaseStep]
}

struct RebaseView: View {
    @ObservedObject var store: RepoStore
    let plan: RebasePlan
    @State private var steps: [RebaseStep]
    @State private var selected: ObjectID?
    @Environment(\.dismiss) private var dismiss

    init(store: RepoStore, plan: RebasePlan) {
        self.store = store
        self.plan = plan
        _steps = State(initialValue: plan.steps)
        _selected = State(initialValue: plan.steps.first?.id)
    }

    private var problem: String? {
        guard let first = steps.first(where: { $0.action != .drop }) else { return L("Keep at least one commit.") }
        if first.action != .pick { return L("The first commit kept has no previous one to be squashed into.") }
        if steps.contains(where: { ($0.action == .pick || $0.action == .squash) && $0.message.allSatisfy(\.isWhitespace) }) { return L("A commit message cannot be empty.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Interactive Rebase").font(.headline)
            Text("Oldest first, drag to reorder. Squash and fixup put the changes into the previous commit kept.").font(.callout).foregroundStyle(.secondary)
            if steps.contains(where: \.isPushed) {
                Label("Some of these commits are already pushed. Rewriting them requires a force push and affects everybody using this branch.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            List(selection: $selected) {
                ForEach($steps) { $step in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Picker("Action", selection: $step.action) {
                            Text("Pick").tag(RebaseStep.Action.pick)
                            Text("Squash, keep message").tag(RebaseStep.Action.squash)
                            Text("Fixup, discard message").tag(RebaseStep.Action.fixup)
                            Text("Drop").tag(RebaseStep.Action.drop)
                        }
                        .labelsHidden().frame(width: 150)
                        Text(step.id.short).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(step.subject).lineLimit(1).strikethrough(step.action == .drop)
                            .foregroundStyle(step.action == .drop || step.action == .fixup ? .secondary : .primary)
                        if step.message != step.originalMessage { Image(systemName: "pencil").foregroundStyle(.blue).help("Message edited") }
                    }
                    .padding(.leading, step.action == .squash || step.action == .fixup ? 18 : 0)
                }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(minHeight: 200)
            if let index = steps.firstIndex(where: { $0.id == selected }), steps[index].action == .pick || steps[index].action == .squash {
                Text("Commit message").font(.subheadline)
                TextEditor(text: $steps[index].message).font(.body.monospaced()).frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
            }
            HStack {
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Rebase") {
                    let steps = steps, first = plan.first
                    dismiss()
                    store.perform("Rebase") { try await $0.rebase(steps, from: first) }
                }
                .buttonStyle(.borderedProminent).disabled(problem != nil || steps == plan.steps || store.busy != nil)
            }
        }
        .padding(18).frame(width: 720, height: 560)
    }
}
