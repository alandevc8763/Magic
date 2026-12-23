import GitCore
import SwiftUI

/// The repositories opened before, shared by all windows.
@MainActor
final class ProjectList: ObservableObject {
    static let shared = ProjectList()
    private static let maxRecent = 100
    /// More git processes at a time would slow each other down, and the open repository, too.
    private static let maxProcesses = 4
    private enum Key { static let recent = "recentRepositories", pinned = "pinnedRepositories" }

    /// Latest first. A pinned project is in here as well, and keeps its place for when it is unpinned.
    @Published private(set) var recent = UserDefaults.standard.stringArray(forKey: Key.recent) ?? []
    @Published private(set) var pinned = UserDefaults.standard.stringArray(forKey: Key.pinned) ?? []
    @Published private(set) var states: [String: ProjectState] = [:]
    private var isRefreshing = false
    private var needsRefresh = false

    var isEmpty: Bool { recent.isEmpty && pinned.isEmpty }

    func add(_ path: String) {
        recent = Array(([path] + recent.filter { $0 != path }).prefix(Self.maxRecent))
        save()
    }

    func remove(_ path: String) {
        recent.removeAll { $0 == path }
        pinned.removeAll { $0 == path }
        states[path] = nil
        save()
    }

    func setPinned(_ path: String, _ value: Bool) {
        pinned.removeAll { $0 == path }
        if value { pinned.append(path) } else if !recent.contains(path) { recent.append(path) }
        save()
    }

    /// Projects whose name, path or branch contains the text; everything for an empty one.
    func matches(_ text: String) -> (pinned: [String], recent: [String]) {
        let text = text.trimmingCharacters(in: .whitespaces)
        func matches(_ path: String) -> Bool {
            if text.isEmpty || path.localizedStandardContains(text) { return true }
            guard case .ready(let summary) = states[path] else { return false }
            return summary.branch?.localizedStandardContains(text) == true
        }
        return (pinned.filter(matches), recent.filter { !pinned.contains($0) && matches($0) })
    }

    /// Reads the state of every project in the background. The list shows the old state until the new one is there.
    func refresh() {
        guard !isRefreshing else { needsRefresh = true; return }
        isRefreshing = true
        Task {
            repeat {
                needsRefresh = false
                await readStates()
            } while needsRefresh
            isRefreshing = false
        }
    }

    private func readStates() async {
        var paths = (pinned + recent.filter { !pinned.contains($0) }).makeIterator()
        await withTaskGroup(of: (String, ProjectState).self) { group in
            func startNext() {
                guard let path = paths.next() else { return }
                group.addTask { (path, await ProjectState.load(path)) }
            }
            for _ in 0..<Self.maxProcesses { startNext() }
            for await (path, state) in group {
                update(path, state)
                startNext()
            }
        }
    }

    private func update(_ path: String, _ state: ProjectState) {
        // It can have been removed from the list meanwhile.
        if states[path] != state, recent.contains(path) || pinned.contains(path) { states[path] = state }
    }

    private func save() {
        UserDefaults.standard.set(recent, forKey: Key.recent)
        UserDefaults.standard.set(pinned, forKey: Key.pinned)
    }
}
