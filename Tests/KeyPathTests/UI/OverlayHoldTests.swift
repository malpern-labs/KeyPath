@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// The keyboard hides for a window it would cover, and one record says who it is hidden for.
/// Windows once shared a single flag: the first to close cleared it for the others, and a
/// window that forgot to clear it kept the keyboard from coming back at all.
@MainActor
final class OverlayHoldTests: XCTestCase {
    private func keyboard(showing: Bool = true) throws -> LiveKeyboardOverlayController {
        let keyboard = try OffscreenKeyboard(showing: showing)
        addTeardownBlock { @MainActor in keyboard.stop() }
        return keyboard.overlay
    }

    func testItComesBackOnlyIfItWasShowing() throws {
        for showing in [true, false] {
            for window in [WindowInTheWay.settings, .settingsSheet, .packPage, .setup, .tour, .update, .help, .otherApp] {
                let overlay = try keyboard(showing: showing)
                overlay.hide(for: window)
                XCTAssertFalse(overlay.isVisible, "\(window)")
                XCTAssertFalse(overlay.canAutoShow, "\(window)")
                overlay.restore(after: window)
                XCTAssertEqual(overlay.isVisible, showing, "\(window)")
                XCTAssertTrue(overlay.canAutoShow, "\(window)")
            }
        }
    }

    func testItComesBackAfterTheLastWindowInEitherOrder() throws {
        for (first, second) in [(WindowInTheWay.update, .setup), (.setup, WindowInTheWay.update)] {
            let overlay = try keyboard()
            overlay.hide(for: .update)
            overlay.hide(for: .setup)
            overlay.restore(after: first)
            XCTAssertFalse(overlay.isVisible, "\(second) is still open.")
            overlay.restore(after: second)
            XCTAssertTrue(overlay.isVisible)
        }
    }

    func testClosingSetupLeavesItHiddenForSettings() throws {
        let overlay = try keyboard()
        overlay.hide(for: .settings)
        overlay.hide(for: .setup)
        overlay.restore(after: .setup)
        XCTAssertFalse(overlay.isVisible, "Settings is still open.")
        XCTAssertFalse(overlay.canAutoShow)
        overlay.restore(after: .settings)
        XCTAssertTrue(overlay.isVisible)
    }

    /// The shortcut still shows the keyboard over Settings. A sheet there then hides it only for itself.
    func testAKeyboardOpenedOverSettingsComesBackAfterASheet() throws {
        let overlay = try keyboard()
        overlay.hide(for: .settings)
        overlay.isVisible = true
        XCTAssertTrue(overlay.isVisible)
        overlay.hide(for: .settingsSheet)
        overlay.isVisible = true
        XCTAssertFalse(overlay.isVisible, "The sheet must stay clear.")
        overlay.restore(after: .settingsSheet)
        XCTAssertTrue(overlay.isVisible)
    }

    func testAKeyboardThePersonClosedStaysClosed() throws {
        let overlay = try keyboard()
        overlay.hide(for: .settings)
        overlay.isVisible = true
        overlay.hideExplicitly()
        overlay.restore(after: .settings)
        XCTAssertFalse(overlay.isVisible)
    }

    func testSettingsClosingBehindAPermissionWindowWaitsForIt() throws {
        let overlay = try keyboard()
        overlay.hide(for: .settings)
        overlay.suppressForApp()
        overlay.restore(after: .settings)
        XCTAssertFalse(overlay.isVisible)
        overlay.restoreFromAppSuppression()
        XCTAssertTrue(overlay.isVisible)
    }

    func testAKeyboardShownOnlyForALayerDoesNotComeBack() throws {
        let overlay = try keyboard(showing: false)
        overlay.layerReveal = OverlayLayerRevealPolicy(configuration: .make(displayMode: .both, delay: .immediate))
        XCTAssertEqual(overlay.layerReveal.layerChanged(isBase: false, overlayAlreadyVisible: false), [.show])
        overlay.window?.orderFront(nil)
        overlay.hide(for: .settings)
        overlay.restore(after: .settings)
        XCTAssertFalse(overlay.isVisible)
    }

    /// Help kept its own flag, so closing it showed the keyboard over Settings.
    func testClosingHelpLeavesItHiddenForSettings() async throws {
        let overlay = try keyboard()
        let help = HelpWindowController(overlay: overlay)
        let window = OffscreenWindow()
        overlay.hide(for: .settings)
        overlay.isVisible = true
        help.show { window }
        XCTAssertFalse(overlay.isVisible)
        XCTAssertFalse(overlay.canAutoShow)
        overlay.hide(for: .setup)
        window.close()
        for _ in 0 ..< 100 where overlay.holds.contains(.help) {
            await Task.yield()
        }
        XCTAssertFalse(overlay.isVisible, "Setup is still open.")
        overlay.restore(after: .setup)
        XCTAssertTrue(overlay.isVisible)
    }

    // MARK: - The pack page

    private func place(_ pack: Pack, on controller: PackDetailWindowController, fromOverlay: Bool, window: OffscreenWindow) {
        controller.place(NSView(), for: pack, packSwitch: PackSwitch(undo: { _ in nil }, tellWithoutPage: { _ in }), fromOverlay: fromOverlay) { window }
    }

    /// Closing finishes just after the window does.
    private func waitUntilClosed(_ controller: PackDetailWindowController) async {
        for _ in 0 ..< 100 where controller.currentPackID != nil {
            await Task.yield()
        }
        XCTAssertNil(controller.currentPackID)
    }

    /// Replacing the page lost track of who had hidden the keyboard, so it never came back.
    func testAPackPageReplacedFromSettingsStillGivesTheKeyboardBack() async throws {
        let overlay = try keyboard()
        let controller = PackDetailWindowController(overlay: overlay)
        let window = OffscreenWindow()
        place(PackRegistry.homeRowMods, on: controller, fromOverlay: true, window: window)
        XCTAssertFalse(overlay.isVisible)
        place(PackRegistry.launcher, on: controller, fromOverlay: false, window: window)
        XCTAssertFalse(overlay.isVisible)
        window.close()
        await waitUntilClosed(controller)
        XCTAssertTrue(overlay.isVisible)
        XCTAssertTrue(overlay.canAutoShow)
    }

    func testAPackPageOpenedOverSettingsDoesNotEndItsHold() async throws {
        let overlay = try keyboard()
        let controller = PackDetailWindowController(overlay: overlay)
        let window = OffscreenWindow()
        overlay.hide(for: .settings)
        place(PackRegistry.homeRowMods, on: controller, fromOverlay: false, window: window)
        place(PackRegistry.launcher, on: controller, fromOverlay: true, window: window)
        window.close()
        await waitUntilClosed(controller)
        XCTAssertFalse(overlay.isVisible, "Settings is still open.")
        overlay.restore(after: .settings)
        XCTAssertTrue(overlay.isVisible)
    }
}
