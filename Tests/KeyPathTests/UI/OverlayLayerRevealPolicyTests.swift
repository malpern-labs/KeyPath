@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

final class OverlayLayerRevealPolicyTests: XCTestCase {
    func testSettingsSheetRestoresOnlyAKeyboardOpenedByChoice() {
        for visible in [false, true] {
            var sheet = SettingsSheetOverlay()
            sheet.begin(visibleByChoice: visible)
            XCTAssertTrue(sheet.isOpen)
            sheet.begin(visibleByChoice: false)
            XCTAssertEqual(sheet.end(), visible)
            XCTAssertFalse(sheet.isOpen)
            XCTAssertFalse(sheet.end())
        }
    }

    private func holdPolicy() -> OverlayLayerRevealPolicy {
        OverlayLayerRevealPolicy(configuration: .make(displayMode: .overlayOnly))
    }

    func testHoldingALayerRevealsAfterTheDelayAndHidesOnRelease() {
        var policy = holdPolicy()
        XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: false), [.scheduleReveal(after: 0.22)])
        XCTAssertEqual(policy.revealTimerFired(), [.show])
        XCTAssertEqual(policy.layerChanged(isBase: true, overlayAlreadyVisible: true), [.scheduleConceal(after: 0.15)])
        XCTAssertEqual(policy.concealTimerFired(), [.hide])
        XCTAssertEqual(policy.state, .idle)
    }

    func testAQuickMoveNeverShowsTheOverlay() {
        var policy = holdPolicy()
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        XCTAssertEqual(policy.keyPressed("h"), [.cancelReveal])
        // A stale timer firing after the cancel must not show it.
        XCTAssertEqual(policy.revealTimerFired(), [])
        XCTAssertEqual(policy.layerChanged(isBase: true, overlayAlreadyVisible: false), [])
        XCTAssertEqual(policy.state, .idle)
    }

    func testModifiersKeepTheHintPendingAndEscapeOnlyHidesAutomaticHints() {
        var policy = holdPolicy()
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        XCTAssertTrue(policy.keyPressed("LeftShift").isEmpty)
        XCTAssertTrue(policy.keyPressed("rctl").isEmpty)
        XCTAssertEqual(policy.revealTimerFired(), [.show])
        XCTAssertEqual(policy.keyPressed("esc"), [.cancelConceal, .hide])
        XCTAssertTrue(policy.concealTimerFired().isEmpty)

        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: true)
        XCTAssertTrue(policy.keyPressed("Escape").isEmpty)
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        XCTAssertEqual(policy.keyPressed("escape"), [.cancelReveal])
        XCTAssertTrue(policy.revealTimerFired().isEmpty)
    }

    func testReleasingBeforeTheDelayCancelsTheReveal() {
        var policy = holdPolicy()
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        XCTAssertEqual(policy.layerChanged(isBase: true, overlayAlreadyVisible: false), [.cancelReveal])
        XCTAssertEqual(policy.revealTimerFired(), [])
    }

    func testSwitchingStraightToAnotherLayerKeepsItUp() {
        var policy = holdPolicy()
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        _ = policy.revealTimerFired()
        _ = policy.layerChanged(isBase: true, overlayAlreadyVisible: true)
        XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: true), [.cancelConceal])
        XCTAssertEqual(policy.state, .revealed)
    }

    func testAnOverlayTheUserOpenedIsLeftAlone() {
        var policy = holdPolicy()
        XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: true), [])
        XCTAssertEqual(policy.layerChanged(isBase: true, overlayAlreadyVisible: true), [])
    }

    func testUserTakingControlStopsTheAutomaticHide() {
        var policy = holdPolicy()
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        _ = policy.revealTimerFired()
        XCTAssertEqual(policy.userTookControl(), [.cancelConceal])
        XCTAssertEqual(policy.layerChanged(isBase: true, overlayAlreadyVisible: true), [])
    }

    func testImmediateHintsIgnoreLaterKeyPresses() {
        var policy = OverlayLayerRevealPolicy(configuration: .make(displayMode: .both, delay: .immediate))
        XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: false), [.show])
        XCTAssertEqual(policy.keyPressed("h"), [])
        XCTAssertEqual(policy.state, .revealed)
    }

    func testListOnlyAndNothingModesNeverShowTheOverlay() {
        for mode in [ContextHUDDisplayMode.hudOnly, .none] {
            var policy = OverlayLayerRevealPolicy(configuration: .make(displayMode: mode))
            XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: false), [], "\(mode)")
        }
    }

    func testChangingDisplayModeCancelsOnlyAutomaticReveals() {
        var policy = OverlayLayerRevealPolicy(configuration: .make(displayMode: .both, delay: .long))
        XCTAssertEqual(policy.layerChanged(isBase: false, overlayAlreadyVisible: false), [.scheduleReveal(after: 0.35)])
        XCTAssertEqual(policy.stopAutomaticReveal(), [.cancelReveal])
        XCTAssertTrue(policy.revealTimerFired().isEmpty)
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: false)
        _ = policy.revealTimerFired()
        XCTAssertEqual(policy.stopAutomaticReveal(), [.cancelConceal, .hide])
        _ = policy.layerChanged(isBase: false, overlayAlreadyVisible: true)
        XCTAssertTrue(policy.stopAutomaticReveal().isEmpty)
    }

    func testStartupNeverCompetesWithAutomaticHintsButExplicitOpensAlwaysWork() {
        for mode in ContextHUDDisplayMode.allCases {
            XCTAssertEqual(LiveKeyboardOverlayController.startupShowAllowed(displayMode: mode, userRequested: false), mode == .none)
            XCTAssertTrue(LiveKeyboardOverlayController.startupShowAllowed(displayMode: mode, userRequested: true))
        }
    }
}
