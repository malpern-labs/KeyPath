import AppKit
import SwiftUI

/// Lets the user drag the Settings window taller or shorter, within the
/// content's own size limits. SwiftUI's `Settings` scene removes `.resizable`
/// whenever it updates the window, so this puts it back.
struct ResizableWindow: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        ResizableWindowView()
    }

    func updateNSView(_: NSView, context _: Context) {}
}

final class ResizableWindowView: NSView {
    @objc private func sheetChanged(_ notification: Notification) {
        let overlay = LiveKeyboardOverlayController.shared
        if notification.name == NSWindow.willBeginSheetNotification {
            overlay.hide(for: .settingsSheet)
        } else {
            overlay.restore(after: .settingsSheet)
        }
    }

    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
        guard let window else {
            observation = nil
            return
        }
        center.addObserver(self, selector: #selector(sheetChanged(_:)), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(sheetChanged(_:)), name: NSWindow.didEndSheetNotification, object: window)
        observation = window.observe(\.styleMask, options: [.initial, .new]) { window, _ in
            MainActor.assumeIsolated {
                if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
            }
        }
    }
}

// MARK: - A window that fits its tab

extension SettingsTab {
    /// How tall the Settings window is on this tab, title bar included. Short tabs
    /// get a short window instead of a few rows above empty space. `nil` leaves the
    /// height to the person: Rules is a long list, and they drag it to suit.
    var fittedWindowHeight: CGFloat? {
        switch self {
        case .status: 470
        case .general: 450
        case .advanced: 570
        case .onScreen: 880
        case .rules: nil
        }
    }

    /// The height Rules opens at until the person drags it.
    static let freeHeightDefault: CGFloat = 760
}

enum SettingsWindowFit {
    static let width: CGFloat = 680

    /// The window's frame at a new height: same top edge and width, and never taller
    /// than the screen allows.
    static func frame(current: CGRect, height: CGFloat, visible: CGRect?) -> CGRect {
        var height = height
        if let visible { height = min(height, visible.height) }
        var frame = current
        frame.origin.y = current.maxY - height
        frame.size.height = height
        if let visible, frame.minY < visible.minY { frame.origin.y = visible.minY }
        return frame
    }
}

/// Resizes the Settings window when the tab changes, as System Settings-style windows
/// do. It acts only on a tab change, so dragging the window on any tab is respected
/// until the next change.
struct WindowFitsTab: NSViewRepresentable {
    let tab: SettingsTab
    let animated: Bool

    final class Coordinator {
        var appliedTab: SettingsTab?
        var freeHeight = SettingsTab.freeHeightDefault
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.appliedTab != tab else { return }
        let isFirst = coordinator.appliedTab == nil
        let previous = coordinator.appliedTab
        coordinator.appliedTab = tab
        let tab = tab
        let animated = animated
        // The window is not attached yet on the first update.
        DispatchQueue.main.async {
            guard let window = view.window else {
                coordinator.appliedTab = previous
                return
            }
            if let previous, previous.fittedWindowHeight == nil {
                coordinator.freeHeight = window.frame.height
            }
            let height = tab.fittedWindowHeight ?? coordinator.freeHeight
            let frame = SettingsWindowFit.frame(
                current: window.frame, height: height, visible: window.screen?.visibleFrame
            )
            guard frame != window.frame else { return }
            window.setFrame(frame, display: true, animate: animated && !isFirst)
        }
    }
}
