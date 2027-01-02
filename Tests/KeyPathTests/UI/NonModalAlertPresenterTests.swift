import AppKit
@testable import KeyPathAppKit
import XCTest

@MainActor
final class NonModalAlertPresenterTests: XCTestCase {
    func testAlertShowsWithoutBlockingAndButtonsWork() {
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.messageText = "Test"
        alert.addButton(withTitle: "Copy Error")
        alert.addButton(withTitle: "Dismiss")
        var copied = 0

        NonModalAlertPresenter.present(alert, onFirstButton: { copied += 1 })

        // present() returned: nothing is waiting on a modal session.
        XCTAssertNil(NSApp.modalWindow)
        XCTAssertTrue(alert.window.isVisible)

        alert.buttons[0].performClick(nil)
        XCTAssertEqual(copied, 1)
        XCTAssertFalse(alert.window.isVisible)
    }

    func testSecondButtonOnlyCloses() {
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.addButton(withTitle: "Copy Error")
        alert.addButton(withTitle: "Dismiss")
        var copied = 0
        NonModalAlertPresenter.present(alert, onFirstButton: { copied += 1 })

        alert.buttons[1].performClick(nil)
        XCTAssertEqual(copied, 0)
        XCTAssertFalse(alert.window.isVisible)
    }

    /// A question about a script or a link opens over whatever app is in front, and typing stays there.
    func testAQuestionOverOtherAppsLeavesThemTheFront() throws {
        let app = NSApplication.shared
        try XCTSkipIf(app.isActive, "This test needs another app in front.")
        let alert = NSAlert()
        alert.addButton(withTitle: "Run Once")
        var answers: [Int] = []
        let shown = NonModalAlertPresenter.present(alert, overOtherApps: true) { answers.append($0) }
        XCTAssertTrue(shown.window.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(shown.window.canHide, "The launcher can hide KeyPath while it is open")
        XCTAssertFalse(shown.window.hidesOnDeactivate)
        XCTAssertTrue(shown.window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(shown.window.isVisible)
        XCTAssertFalse(shown.window.isKeyWindow)
        XCTAssertFalse(app.isActive)
        alert.buttons[0].performClick(nil)
        XCTAssertEqual(answers, [0])
        XCTAssertFalse(app.isActive)
    }
}
