import AppKit

/// macOS refuses to quit an app, and cancels a log-out, while one of its windows shows a sheet, and the
/// app is never told. KeyPath answers what it was asking and puts the keyboard back when it quits, so
/// none of its sheets needs that. Covers every sheet shown while this is kept.
@MainActor
final class QuitWithSheetOpen: NSObject {
    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sheetWillOpen(_:)), name: NSWindow.willBeginSheetNotification, object: nil
        )
    }

    @objc private func sheetWillOpen(_ notification: Notification) {
        guard let parent = notification.object as? NSWindow else { return }
        // The sheet is attached only after this.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                for sheet in parent.sheets {
                    sheet.preventsApplicationTerminationWhenModal = false
                }
            }
        }
    }
}
