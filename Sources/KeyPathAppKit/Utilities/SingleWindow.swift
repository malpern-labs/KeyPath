import AppKit

/// The one window a controller shows. It knows when that window has closed, and nothing else
/// does: a window in the Dock is not visible either, but it is still open.
@MainActor
final class SingleWindow {
    private var window: NSWindow?
    private var isClosing = false
    private var onClose: (@MainActor () -> Void)?
    private var closeObserver: NSObjectProtocol?

    /// The window, until it starts to close.
    var open: NSWindow? {
        isClosing ? nil : window
    }

    /// Brings the open window to the front, out of the Dock if it is there. Returns nil when
    /// there is none, having first finished a close that was still waiting its turn.
    func bringBack() -> NSWindow? {
        guard let open else {
            finishClosing(window)
            return nil
        }
        if open.isMiniaturized { open.deminiaturize(nil) }
        open.makeKeyAndOrderFront(nil)
        return open
    }

    /// - Parameter onClose: Runs once, just after this window closes, so it may open another.
    func show(_ newWindow: NSWindow, onClose: @escaping @MainActor () -> Void) {
        finishClosing(window)
        window = newWindow
        self.onClose = onClose
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: newWindow, queue: nil
        ) { [weak self, weak newWindow] _ in
            MainActor.assumeIsolated {
                self?.isClosing = true
                Task { @MainActor in self?.finishClosing(newWindow) }
            }
        }
        newWindow.makeKeyAndOrderFront(nil)
    }

    func close() {
        open?.close()
    }

    /// Runs `onClose` now for a close that was still waiting its turn.
    func finishClosing() {
        if isClosing { finishClosing(window) }
    }

    /// A window that is no longer the current one has nothing left to finish.
    private func finishClosing(_ closed: NSWindow?) {
        guard let closed, closed === window else { return }
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = nil
        window = nil
        isClosing = false
        let finish = onClose
        onClose = nil
        finish?()
    }
}
