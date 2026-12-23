import GitCore
import SwiftUI

@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()
    #if UITEST
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Magic-UITest-\(getpid())")
    #else
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Magic/Plugins")
    #endif

    @Published private(set) var plugins: [Plugin] = []
    @Published private(set) var problems: [String] = []
    /// A plugin runs any code, so it is off until the user enables it.
    @Published private(set) var enabled = Set(UserDefaults.standard.stringArray(forKey: Preferences.Key.enabledPlugins) ?? [])

    private init() { reload() }

    func reload() { (plugins, problems) = Plugin.load(from: Self.directory) }

    func setEnabled(_ plugin: Plugin, _ value: Bool) {
        if value { enabled.insert(plugin.id) } else { enabled.remove(plugin.id) }
        UserDefaults.standard.set(enabled.sorted(), forKey: Preferences.Key.enabledPlugins)
    }

    func active(for context: Plugin.Context) -> [Plugin] {
        plugins.filter { $0.manifest.context == context && enabled.contains($0.id) }
    }
}
