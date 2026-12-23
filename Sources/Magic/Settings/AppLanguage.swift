import GitCore
import SwiftUI

/// The language macOS picks for the app. It is the setting which System Settings > Language & Region shows for the app, too.
enum AppLanguage: String, CaseIterable {
    case system, english = "en", traditionalChinese = "zh-Hant"

    private static let key = "AppleLanguages"
    /// The language of the running app; a change applies to the next launch.
    static var atLaunch = AppLanguage.system

    static var current: AppLanguage {
        // The value of the app only: the standard defaults fall back to the languages of the system.
        let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0)?[key] as? [String] }
        guard let first = own?.first else { return .system }
        return first.hasPrefix("zh") ? .traditionalChinese : .english
    }

    func save() {
        if self == .system { UserDefaults.standard.removeObject(forKey: Self.key) } else { UserDefaults.standard.set([rawValue], forKey: Self.key) }
    }

    var title: String {
        switch self {
        case .system: return L("Same as macOS")
        case .english: return "English"
        case .traditionalChinese: return "繁體中文"
        }
    }

    /// Opens the app again once this process has ended.
    @MainActor static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "for i in $(seq 100); do kill -0 \"$1\" 2>/dev/null || exec open \"$2\"; sleep 0.1; done", "sh",
                             String(getpid()), Bundle.main.bundlePath]
        do { try process.run() } catch { return }
        NSApp.terminate(nil)
    }
}
