import AppKit
import SwiftUI

/// Manages a standalone window for displaying help documentation from the Help menu.
@MainActor
final class HelpWindowController {
    static let shared = HelpWindowController()

    private let help = SingleWindow()
    private let overlay: LiveKeyboardOverlayController

    init(overlay: LiveKeyboardOverlayController = .shared) {
        self.overlay = overlay
    }

    /// Opens the help browser with a navigable sidebar of all topics.
    func showBrowser() {
        showBrowser(selecting: nil)
    }

    /// Opens the help browser with a specific topic pre-selected.
    func showBrowser(selecting topic: HelpTopic?) {
        show {
            let newWindow = NSWindow(contentViewController: NSHostingController(rootView: HelpBrowserView(initialTopic: topic)))
            newWindow.title = String(localized: "KeyPath Help")
            newWindow.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.setContentSize(NSSize(width: 850, height: 650))
            newWindow.center()
            return newWindow
        }
    }

    /// Brings Help forward, in the window that is open or in a new one.
    func show(makeWindow: () -> NSWindow) {
        if help.bringBack() == nil {
            overlay.hide(for: .help)
            help.show(makeWindow()) { [overlay] in overlay.restore(after: .help) }
        }
        overlay.comeForwardForWindow()
    }

    /// Opens a single help topic in the browser (backwards-compatible deep link).
    func show(resource: String, title _: String) {
        let topic = HelpTopic.topic(forResource: resource)
        showBrowser(selecting: topic)
    }
}
