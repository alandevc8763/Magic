import GitCore
import SwiftUI

/// Lists the repositories opened before. A window without a repository shows it, and so does the window "Projects".
@MainActor
struct ProjectsView: View {
    var error: String?
    let open: @MainActor (String) -> Void
    @ObservedObject private var projects = ProjectList.shared
    @State private var filter = ""
    @FocusState private var isFilterFocused: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if projects.isEmpty { welcome } else { list }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { projects.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in projects.refresh() }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
            Text(verbatim: "Magic").font(.largeTitle.bold())
            Text("Git for your Mac").foregroundStyle(.secondary)
            errorText
            openButton.controlSize(.large).buttonStyle(.borderedProminent)
            cloneButton.controlSize(.large)
            UpdateButton()
        }
        .padding(24)
    }

    private var list: some View {
        let shown = projects.matches(filter)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                TextField("Filter by name, path or branch", text: $filter)
                    .textFieldStyle(.roundedBorder).focused($isFilterFocused)
                    .onSubmit { if let first = (shown.pinned + shown.recent).first { open(first) } }
                UpdateButton()
                cloneButton
                openButton
            }
            .padding(12)
            Divider()
            errorText.padding(errorText == nil ? 0 : 10)
            if shown.pinned.isEmpty, shown.recent.isEmpty {
                Text("No project matches").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !shown.pinned.isEmpty { Section("Pinned") { rows(shown.pinned) } }
                    if !shown.recent.isEmpty { Section("Recent") { rows(shown.recent) } }
                }
                .accessibilityLabel("Projects")
            }
        }
        .onAppear { isFilterFocused = true }
    }

    private func rows(_ paths: [String]) -> some View {
        ForEach(paths, id: \.self) { path in
            ProjectRow(path: path, state: projects.states[path], isPinned: projects.pinned.contains(path),
                       open: { open(path) }, setPinned: { projects.setPinned(path, $0) })
                .contextMenu {
                    Button("Open") { open(path) }
                    if projects.pinned.contains(path) {
                        Button("Unpin") { projects.setPinned(path, false) }
                    } else {
                        Button("Pin") { projects.setPinned(path, true) }
                    }
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        .disabled(projects.states[path] == .missing)
                    TerminalButton(folder: path).disabled(projects.states[path] == .missing)
                    Button("Copy Path") { copyToPasteboard(path) }
                    Divider()
                    // Only the entry: the folder stays.
                    Button("Remove from List") { projects.remove(path) }
                }
        }
    }

    private var errorText: Text? { error.map { Text($0).foregroundStyle(.red) } }

    private var openButton: some View {
        Button("Open Repository…") { if let path = chooseRepository() { open(path) } }.keyboardShortcut("o")
    }

    private var cloneButton: some View {
        Button("Clone…") { openWindow(id: "clone") }
    }
}

private struct ProjectRow: View {
    let path: String
    let state: ProjectState?
    let isPinned: Bool
    let open: () -> Void
    let setPinned: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button { setPinned(!isPinned) } label: {
                Image(systemName: isPinned ? "star.fill" : "star").foregroundStyle(isPinned ? Color.yellow : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain).help(isPinned ? L("Unpin") : L("Pin")).accessibilityLabel(isPinned ? L("Unpin") : L("Pin"))
            Button(action: open) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(URL(fileURLWithPath: path).lastPathComponent).fontWeight(.medium)
                        Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                    }
                    .lineLimit(1).opacity(state == .missing ? 0.5 : 1)
                    Spacer(minLength: 12)
                    badges
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    @ViewBuilder private var badges: some View {
        switch state {
        case nil: EmptyView()
        case .missing: Text("Missing").font(.caption).foregroundStyle(.orange)
        case .unreadable: Text("Cannot be read").font(.caption).foregroundStyle(.orange)
        case .ready(let summary):
            HStack(spacing: 8) {
                if summary.changes > 0 { count("pencil", summary.changes, .orange, L("Changed files: \(summary.changes)")) }
                if summary.ahead > 0 { count("arrow.up", summary.ahead, .blue, L("Commits to push: \(summary.ahead)")) }
                if summary.behind > 0 { count("arrow.down", summary.behind, .green, L("Commits to pull, as of the last fetch: \(summary.behind)")) }
                let branch = summary.branch ?? summary.head.map { L("Detached HEAD: \($0.short)") } ?? ""
                // Shortened here, as a frame with a maximum width would always take that width.
                Label(branch.count > 36 ? branch.prefix(17) + "…" + branch.suffix(17) : branch, systemImage: "arrow.triangle.branch")
                    .font(.caption).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    .help(branch)
            }
            .fixedSize()
        }
    }

    private func count(_ icon: String, _ number: Int, _ color: Color, _ help: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).imageScale(.small)
            Text("\(number)").monospacedDigit()
        }
        .font(.caption.weight(.semibold)).foregroundStyle(color).fixedSize()
        .help(help).accessibilityElement(children: .ignore).accessibilityLabel(help)
    }
}

/// The list in its own window, to get to another project while one is open.
struct ProjectsWindow: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        ProjectsView { path in
            openWindow(id: "repo", value: path)
            dismissWindow(id: "projects")
        }
        .frame(minWidth: 560, minHeight: 360)
    }
}

@MainActor
func chooseRepository() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = L("Open")
    return panel.runModal() == .OK ? panel.url?.path : nil
}
