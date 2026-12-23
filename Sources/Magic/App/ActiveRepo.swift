import AppKit
import SwiftUI

/// The repository of the window in front, which the menu commands work on.
@MainActor
final class ActiveRepo {
    static let shared = ActiveRepo()
    private var stores: [ObjectIdentifier: RepoStore] = [:]
    /// Remembered from the notifications, as `NSApp.mainWindow` is not always up to date.
    private var window: ObjectIdentifier?

    /// Nil if the window in front shows something else, like the settings or the projects.
    var store: RepoStore? { window.flatMap { stores[$0] } }

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { notification in
            guard let window = (notification.object as? NSWindow).map(ObjectIdentifier.init) else { return }
            MainActor.assumeIsolated { ActiveRepo.shared.window = window }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            guard let window = (notification.object as? NSWindow).map(ObjectIdentifier.init) else { return }
            MainActor.assumeIsolated { ActiveRepo.shared.stores[window] = nil }
        }
    }

    fileprivate func set(_ store: RepoStore, for window: NSWindow) {
        stores[ObjectIdentifier(window)] = store
        if self.window == nil || window.isMainWindow { self.window = ObjectIdentifier(window) }
    }
}

/// Tells `ActiveRepo` which window shows the repository.
struct RepoWindowReader: NSViewRepresentable {
    let store: RepoStore

    final class View: NSView {
        var store: RepoStore? { didSet { report() } }
        override func viewDidMoveToWindow() { report() }
        private func report() {
            if let window, let store { ActiveRepo.shared.set(store, for: window) }
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) { if view.store !== store { view.store = store } }
}
