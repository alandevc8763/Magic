import AppKit
import GitCore
import UserNotifications

/// Keeps the app up to date: a new version is downloaded in the background and takes the place of the app when it quits.
@MainActor
final class UpdateStore: NSObject, ObservableObject {
    static let shared = UpdateStore()
    enum State: Equatable {
        case idle, checking
        case downloading(AppRelease)
        /// There is a new version, but it is not downloaded without being asked, or cannot be installed here.
        case available(AppRelease)
        case ready(AppRelease, URL)
    }

    @Published private(set) var state = State.idle
    private static let feed = URL(string: "https://api.github.com/repos/alandevc8763/Magic/releases/latest")
    private static let interval: TimeInterval = 6 * 3600
    /// Set for the relaunch only, so that the windows come back even if macOS is set to close them.
    private static let keepsWindows = "NSQuitAlwaysKeepsWindows"
    private var updater: AppUpdater?
    private var lastCheck = Date.distantPast
    private var notifies = true

    /// Only an installed app replaces itself: not a build in the folder of its sources, nor one where the user may not write.
    var canInstall: Bool {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        return folder.pathComponents.contains("Applications") && FileManager.default.isWritableFile(atPath: folder.path)
            && FileManager.default.isWritableFile(atPath: Bundle.main.bundlePath)
    }

    var newVersion: AppVersion? {
        switch state {
        case .available(let release), .ready(let release, _): return release.version
        default: return nil
        }
    }

    func start() {
        UserDefaults.standard.removeObject(forKey: Self.keepsWindows)
        var feed = Self.feed
        #if UITEST
        // Tests use a server of their own, and no notifications, as these ask the user for permission.
        feed = ProcessInfo.processInfo.environment["MAGIC_UPDATE_FEED"].flatMap(URL.init)
        notifies = false
        #else
        UNUserNotificationCenter.current().delegate = self
        #endif
        updater = feed.flatMap { AppUpdater(feed: $0, app: Bundle.main.bundleURL) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UpdateStore.shared.installWhileQuitting() }
        }
        Task {
            while !Task.isCancelled {
                // The clock of a sleeping Mac stands still, hence the comparison of dates.
                if Preferences.updatesAutomatically, Date().timeIntervalSince(lastCheck) > Self.interval { try? await check() }
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
    }

    /// Looks for a new version, and downloads it if it can be installed.
    private func check(downloads: Bool = true) async throws {
        guard let updater else { return }
        switch state {
        case .checking, .downloading: return
        default: break
        }
        let before = state
        state = .checking
        do {
            let release = try await updater.newRelease()
            lastCheck = Date()
            guard let release else { state = .idle; return }
            if case .ready(let old, let app) = before {
                if old == release { state = before; return }
                try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
            }
            guard downloads, canInstall else { state = .available(release); return }
            try await download(release)
        } catch {
            if state == .checking { state = before }
            throw error
        }
    }

    private func download(_ release: AppRelease) async throws {
        guard let updater else { return }
        state = .downloading(release)
        do {
            state = .ready(release, try await updater.prepare(release))
            notify(release)
        } catch {
            state = .available(release)
            throw error
        }
    }

    // MARK: Actions of the user

    func checkNow() {
        Task {
            do {
                try await check(downloads: Preferences.updatesAutomatically)
                switch state {
                case .idle: alert(L("Magic is up to date."), L("You have version \(updater?.version.description ?? "")."))
                case .ready, .available: update()
                default: break
                }
            } catch { alert(L("The update failed."), error.localizedDescription) }
        }
    }

    /// Asks for the relaunch, or gets the new version first.
    func update() {
        switch state {
        case .ready(let release, _):
            let question = NSAlert()
            question.messageText = L("Magic \(release.version.description) is ready.")
            question.informativeText = L("Relaunching takes a moment and opens your projects again. Otherwise the update is installed when you quit Magic.")
            question.addButton(withTitle: L("Relaunch"))
            question.addButton(withTitle: L("Later"))
            if question.runModal() == .alertFirstButtonReturn { relaunch() }
        case .available(let release):
            guard canInstall else { NSWorkspace.shared.open(release.page); return }
            Task {
                do { try await download(release); update() } catch { alert(L("The update failed."), error.localizedDescription) }
            }
        default: break
        }
    }

    /// Installs the new version and opens it with the same windows.
    func relaunch() {
        guard case .ready = state else { return }
        // Quitting would interrupt git in the middle of a push or a rebase.
        guard RepoStore.runningCommands == 0 else {
            alert(L("Magic is still working."), L("Relaunch it when the current command has finished."))
            return
        }
        UserDefaults.standard.set(true, forKey: Self.keepsWindows)
        AppLanguage.relaunch()
    }

    private func installWhileQuitting() {
        guard case .ready(_, let app) = state, let updater else { return }
        // If it fails, the old version stays, and the next check tries again.
        do { try updater.install(app) } catch { NSLog("%@", error.localizedDescription) }
        state = .idle
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

// MARK: Notification

extension UpdateStore: UNUserNotificationCenterDelegate {
    private func notify(_ release: AppRelease) {
        let key = "notifiedVersion", version = release.version.description
        guard notifies, UserDefaults.standard.string(forKey: key) != version else { return }
        UserDefaults.standard.set(version, forKey: key)
        Task {
            let center = UNUserNotificationCenter.current()
            // Without the permission there is still the button in the window.
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = L("Magic \(version) is ready.")
            content.body = L("Click to relaunch and update.")
            try? await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { UpdateStore.shared.relaunch() }
    }
}
