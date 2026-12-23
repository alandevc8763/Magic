import GitCore
import SwiftUI

/// Opens further repositories as tabs of the existing window.
struct TabJoiner: NSViewRepresentable {
    final class View: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Also for a restored window, which is a tab already, so that further repositories join it.
            window.tabbingIdentifier = "repo"
            join(window)
            // Restored windows are not visible yet, they find each other only now.
            DispatchQueue.main.async { [self] in
                join(window)
                window.makeKeyAndOrderFront(nil)
            }
        }

        private func join(_ window: NSWindow) {
            guard window.tabbedWindows == nil else { return }
            NSApp.windows.first { $0 !== window && $0.isVisible && $0.tabbingIdentifier == "repo" }?.addTabbedWindow(window, ordered: .above)
        }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}
