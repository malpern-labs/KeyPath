@testable import KeyPathAppKit
import XCTest

/// Opening the launcher can show a hidden keyboard and bring KeyPath forward. Letting go without
/// choosing once left both that way.
@MainActor
final class LauncherSessionTests: XCTestCase {
    /// The other apps on the Mac, as the launcher sees and changes them.
    @MainActor
    private final class Apps {
        var isHidden: Bool
        var inFront: String
        var changes: [String] = []

        init(isHidden: Bool, inFront: String) {
            self.isHidden = isHidden
            self.inFront = inFront
        }

        var presence: AppPresence {
            AppPresence(
                isHidden: { self.isHidden },
                isInFront: { self.inFront == "KeyPath" },
                hide: {
                    self.isHidden = true
                    self.changes.append("hide")
                },
                comeForward: {
                    self.isHidden = false
                    self.inFront = "KeyPath"
                    self.changes.append("forward")
                },
                returnToOtherApp: {
                    let before = self.inFront
                    guard before != "KeyPath" else { return nil }
                    return {
                        self.inFront = before
                        self.changes.append("back to \(before)")
                    }
                }
            )
        }
    }

    private func launcher(showing: Bool, appHidden: Bool = false, inFront: String = "Safari") throws -> (LiveKeyboardOverlayController, Apps) {
        let keyboard = try OffscreenKeyboard(showing: showing)
        addTeardownBlock { @MainActor in keyboard.stop() }
        let apps = Apps(isHidden: appHidden, inFront: inFront)
        keyboard.overlay.appPresence = apps.presence
        return (keyboard.overlay, apps)
    }

    func testLettingGoWithoutChoosingPutsTheKeyboardAndTheOtherAppBack() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward", "back to Safari"])
        XCTAssertNil(overlay.launcherSession)
    }

    func testLettingGoWithoutChoosingHidesKeyPathAgain() throws {
        let (overlay, apps) = try launcher(showing: false, appHidden: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward", "hide"])
    }

    func testAChoicePutsTheKeyboardBackOnceWhicheverMessageComesFirst() throws {
        let action = { (overlay: LiveKeyboardOverlayController) in overlay.noteLauncherActionDispatched() }
        let layer = { (overlay: LiveKeyboardOverlayController) in overlay.handleLauncherLayerTransition(normalizedLayer: "base") }
        for (order, steps) in [("action first", [action, layer]), ("layer first", [layer, action])] {
            let (overlay, apps) = try launcher(showing: false, appHidden: true)
            overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
            for step in steps {
                step(overlay)
                XCTAssertFalse(overlay.isVisible, order)
                XCTAssertEqual(apps.changes, ["forward", "hide"], order)
            }
        }
    }

    /// The chosen app comes forward by itself. Going back to the old one could land on top of it.
    func testAChoiceLeavesTheFrontToWhatWasChosen() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        XCTAssertFalse(overlay.isVisible)
        XCTAssertEqual(apps.changes, ["forward"])
    }

    /// The engine and KeyPath both report the layer, so the same one can arrive again.
    func testAnEndedLauncherDoesNotStartAgainUntilItsLayerIsLeft() throws {
        let (overlay, apps) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertFalse(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertEqual(apps.changes, ["forward"])
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        XCTAssertTrue(overlay.isVisible)
    }

    func testAKeyboardAlreadyShowingStays() throws {
        let (overlay, apps) = try launcher(showing: true)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.noteLauncherActionDispatched()
        XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(apps.changes, [])
    }

    func testTurningTheKeyboardOnOrOffMeanwhileWins() throws {
        for appHidden in [false, true] {
            let (on, apps) = try launcher(showing: false, appHidden: appHidden)
            on.handleLauncherLayerTransition(normalizedLayer: "launcher")
            on.hideExplicitly()
            on.isVisible = true
            on.handleLauncherLayerTransition(normalizedLayer: "base")
            XCTAssertTrue(on.isVisible)
            XCTAssertFalse(apps.changes.contains("hide"), "Hiding KeyPath would hide the keyboard too.")
        }
        let (off, _) = try launcher(showing: true)
        off.handleLauncherLayerTransition(normalizedLayer: "launcher")
        off.hideExplicitly()
        off.handleLauncherLayerTransition(normalizedLayer: "base")
        XCTAssertFalse(off.isVisible)
        XCTAssertFalse(off.canAutoShow)
    }

    /// A layer opened from the launcher is still part of it, and another held layer is where it began.
    func testItEndsWhereItBegan() throws {
        let (overlay, _) = try launcher(showing: false)
        overlay.viewModel.liveLayerName = "nav"
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.handleLauncherLayerTransition(normalizedLayer: "window")
        XCTAssertTrue(overlay.isVisible)
        overlay.handleLauncherLayerTransition(normalizedLayer: "nav")
        XCTAssertFalse(overlay.isVisible)
    }

    func testAWindowOpenedMeanwhileDoesNotKeepTheLaunchersKeyboard() throws {
        let (overlay, _) = try launcher(showing: false)
        overlay.handleLauncherLayerTransition(normalizedLayer: "launcher")
        overlay.hide(for: .settings)
        overlay.handleLauncherLayerTransition(normalizedLayer: "base")
        overlay.restore(after: .settings)
        XCTAssertFalse(overlay.isVisible)
    }
}
