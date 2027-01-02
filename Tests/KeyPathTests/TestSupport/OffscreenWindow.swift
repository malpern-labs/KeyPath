import AppKit
@testable import KeyPathAppKit

/// A window that answers as a real one does, but never reaches the screen.
@MainActor
final class OffscreenWindow: NSWindow {
    private var showing = false
    private var inDock = false
    private(set) var timesBroughtForward = 0

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 80, height: 30), styleMask: [.borderless], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    override var isVisible: Bool {
        showing && !inDock
    }

    override var isMiniaturized: Bool {
        inDock
    }

    override func miniaturize(_: Any?) {
        inDock = true
    }

    override func deminiaturize(_: Any?) {
        inDock = false
    }

    override func orderFront(_: Any?) {
        showing = true
    }

    override func makeKeyAndOrderFront(_: Any?) {
        showing = true
        timesBroughtForward += 1
    }

    override func orderOut(_: Any?) {
        showing = false
    }

    /// Called each time a sheet opens or closes.
    var sheetChanged: () -> Void = {}
    private var question: (window: NSWindow, ended: ((NSApplication.ModalResponse) -> Void)?)?

    override var attachedSheet: NSWindow? {
        question?.window
    }

    override func beginSheet(_ window: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        question = (window, completionHandler)
        sheetChanged()
    }

    override func endSheet(_ window: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard let ended = question, ended.window === window else { return }
        question = nil
        ended.ended?(returnCode)
        sheetChanged()
    }

    override func endSheet(_ window: NSWindow) {
        endSheet(window, returnCode: .stop)
    }

    override func close() {
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: self)
        showing = false
        inDock = false
    }
}

/// An on-screen keyboard of a test's own, in a window that never reaches the screen.
@MainActor
final class OffscreenKeyboard {
    let preferences: IsolatedPreferenceDefaults
    let overlay: LiveKeyboardOverlayController

    init(showing: Bool) throws {
        preferences = try IsolatedPreferenceDefaults()
        overlay = LiveKeyboardOverlayController(defaults: preferences.defaults, appState: nil)
        overlay.appPresence = .none
        overlay.setOnboardingCompleted(true)
        let window = OffscreenWindow()
        overlay.window = window
        if showing { window.orderFront(nil) }
    }

    func stop() {
        overlay.dismissHintBubble()
        overlay.window = nil
    }
}

extension AppPresence {
    /// KeyPath is the only app there is, and nothing on the Mac changes.
    static let none = AppPresence(isHidden: { false }, isInFront: { true }, hide: {}, comeForward: {}, returnToOtherApp: { nil })
}
