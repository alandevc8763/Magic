import GitCore
import SwiftUI

/// Shows up once there is a new version.
struct UpdateButton: View {
    @ObservedObject private var updates = UpdateStore.shared

    var body: some View {
        if let version = updates.newVersion {
            Button { updates.update() } label: {
                Label("Update to \(version.description)", systemImage: "arrow.down.app.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent).help("Install the new version of Magic")
        }
    }
}

struct UpdatePreferences: View {
    @ObservedObject private var updates = UpdateStore.shared
    @AppStorage(Preferences.Key.updatesAutomatically) private var updatesAutomatically = true

    var body: some View {
        Toggle("Update Magic automatically", isOn: $updatesAutomatically)
        HStack {
            Text(status).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Check Now") { updates.checkNow() }.disabled(isBusy)
        }
    }

    private var isBusy: Bool {
        switch updates.state {
        case .checking, .downloading: return true
        default: return false
        }
    }

    private var status: String {
        switch updates.state {
        case .idle: return L("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
        case .checking: return L("Looking for a new version…")
        case .downloading(let release): return L("Downloading \(release.version.description)…")
        case .available(let release): return L("Version \(release.version.description) is available.")
        case .ready(let release, _): return L("Version \(release.version.description) is installed when you quit Magic.")
        }
    }
}
