import GitCore
import SwiftUI

/// Settings of the app. Git's own settings stay in the configuration of git.
enum Preferences {
    enum PullMode: String, CaseIterable { case fastForward, merge, rebase }
    enum Key {
        static let historyLimit = "historyLimit", pullMode = "pullMode", fetchMinutes = "fetchMinutes"
        static let diffFontSize = "diffFontSize", gitPath = "gitPath", enabledPlugins = "enabledPlugins"
        static let updatesAutomatically = "updatesAutomatically", terminalApp = "terminalApp"
        static let splitsDiff = "splitsDiff", ignoresSpace = "ignoresSpace"
    }
    static let defaultHistoryLimit = 100_000
    static let defaultDiffFontSize = 12.0
    static let defaultFetchMinutes = 15

    private static var store: UserDefaults { .standard }
    static var historyLimit: Int { store.object(forKey: Key.historyLimit) as? Int ?? defaultHistoryLimit }
    static var pullMode: PullMode { store.string(forKey: Key.pullMode).flatMap(PullMode.init) ?? .fastForward }
    /// 0 turns fetching in the background off.
    static var fetchMinutes: Int { store.object(forKey: Key.fetchMinutes) == nil ? defaultFetchMinutes : store.integer(forKey: Key.fetchMinutes) }
    static var diffFontSize: Double { store.object(forKey: Key.diffFontSize) as? Double ?? defaultDiffFontSize }

    static var updatesAutomatically: Bool { store.object(forKey: Key.updatesAutomatically) as? Bool ?? true }

    static var ignoresSpace: Bool { store.bool(forKey: Key.ignoresSpace) }

    static var terminalApp: String { store.string(forKey: Key.terminalApp) ?? TerminalApp.defaultID }

    static func applyGitPath() {
        let path = store.string(forKey: Key.gitPath) ?? ""
        GitRunner.gitPath = path.isEmpty ? nil : path
    }
}

extension Preferences.PullMode {
    var title: String {
        switch self {
        case .fastForward: return L("Fast-forward only")
        case .merge: return L("Merge remote changes")
        case .rebase: return L("Rebase onto the remote branch")
        }
    }
    var core: GitRepository.PullMode {
        switch self {
        case .fastForward: return .fastForward
        case .merge: return .merge
        case .rebase: return .rebase
        }
    }
}
