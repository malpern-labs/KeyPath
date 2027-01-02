@testable import KeyPathAppKit
import KeyPathCore
import KeyPathWizardCore
import XCTest

@MainActor
final class SessionFailureRecoveryMessageTests: XCTestCase {
    func testPhantomHeldKeysAreReleasedOnceAfterTheLimit() {
        let limit = ServiceLifecycleCoordinator.phantomHeldKeyRelease
        let release = ServiceLifecycleCoordinator.phantomHeldKeysToRelease
        // A key held for less than the limit is a real press; leave it alone.
        XCTAssertEqual(release([0], limit - 1, []), [])
        XCTAssertEqual(release([0, 49], limit, []), [0, 49])
        // Each key is released once; a key that stays held is not retried.
        XCTAssertEqual(release([0, 49], limit + 10, [0]), [49])
        XCTAssertEqual(release([0], limit + 10, [0]), [])
        XCTAssertEqual(release([], limit + 10, []), [])
    }

    func testHeldKeysWarningNamesTheKeyToRelease() {
        XCTAssertEqual(ServiceLifecycleCoordinator.heldKeysWarning([49]),
                       "Remapping is waiting because macOS reports the \u{201C}space\u{201D} key as held down. Press and release it to resume.")
        let several = ServiceLifecycleCoordinator.heldKeysWarning([0, 49])
        XCTAssertTrue(several.contains("these keys as held down: \u{201C}a\u{201D}, \u{201C}space\u{201D}."), several)
        XCTAssertTrue(several.hasSuffix("Press and release each one to resume."), several)
    }

    func testConfirmedDenialExplainsBothGrantsAndRelaunch() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("missing-current-process-permission")
        XCTAssertTrue(message.hasPrefix("Enable \(AccessibilityPermissionPresentation.current.name)"))
        XCTAssertTrue(message.contains("quit and reopen KeyPath"))
    }

    func testDisabledTapOffersPermissionRecoveryWithoutClaimingRevocation() {
        for cause in ["tap-disabled-by-user-input", "modifying-tap-unavailable", "modifying-tap-not-enabled"] {
            let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage(cause)
            XCTAssertTrue(message.contains("If access is disabled, enable it"), cause)
            XCTAssertTrue(message.contains("quit and reopen KeyPath"), cause)
            XCTAssertFalse(message.contains("revoked"), cause)
        }
    }

    func testObservedDisableDoesNotAssumeTimeoutOrDenial() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("tap-disabled-observed")
        XCTAssertTrue(message.contains("inactive"))
        XCTAssertFalse(message.contains("timed out"))
        XCTAssertFalse(message.contains("System Settings"))
    }

    func testOnlyTransientCaptureFailuresCanRestart() {
        XCTAssertTrue(TapRecoveryBudget.handles("output-queue-overrun"))
        XCTAssertFalse(TapRecoveryBudget.handles("output-channel-unavailable"))
        XCTAssertTrue(TapRecoveryBudget.handles("tap-disabled-observed"))
        XCTAssertTrue(TapRecoveryBudget.handles("tap-disabled-by-timeout"))
        for cause in ["tap-disabled-by-user-input", "missing-current-process-permission", "modifying-tap-unavailable", "unknown"] {
            XCTAssertFalse(TapRecoveryBudget.handles(cause))
        }
    }

    func testRepeatedLossStopsAndMissingAccessNeverSpendsRetry() {
        var budget = TapRecoveryBudget()
        let start = ContinuousClock.now
        XCTAssertEqual(budget.decision(now: start, access: .denied), .missingAccess)
        XCTAssertEqual(budget.decision(now: start, access: .granted), .retry)
        XCTAssertEqual(budget.decision(now: start, access: nil), .unavailable)
        budget.recordAttempt(now: start, nonce: UUID().uuidString)
        XCTAssertEqual(budget.decision(now: start, access: .denied), .missingAccess)
        XCTAssertEqual(budget.decision(now: start + .seconds(59), access: .granted), .cooldown)
        XCTAssertEqual(budget.decision(now: start + .seconds(60), access: .granted), .retry)
    }

    func testActualTimeoutRemainsDistinctFromPermissionDenial() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("tap-disabled-by-timeout")
        XCTAssertTrue(message.contains("timed out"))
        XCTAssertFalse(message.contains("System Settings"))
    }

    func testUnknownFailureKeepsItsDiagnosticAndRecoveryAction() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("runtime-unavailable")
        XCTAssertFalse(message.contains("runtime-unavailable"))
        XCTAssertTrue(message.contains("Quit and reopen KeyPath"))
    }

    func testCapsOwnershipFailureExplainsTheSingleKeyboardRequirement() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("managed-caps-ownership-lost")
        XCTAssertTrue(message.contains("second identical keyboard"))
        XCTAssertTrue(message.contains("quit and reopen KeyPath"))
        XCTAssertFalse(message.contains("System Settings"))
    }

    /// An unplugged keyboard is not an ownership fault: the message names the
    /// disconnect and the fix, and does not ask for a relaunch.
    func testCapsKeyboardDisconnectAsksToChooseAgain() {
        let message = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage(SessionCapsRuntimeSupport.keyboardDisconnectedReason)
        XCTAssertTrue(message.contains("disconnected"))
        XCTAssertTrue(message.contains("Settings → Status → Caps Lock remapping"))
        XCTAssertFalse(message.contains("quit and reopen"))
    }

    func testPausedCapsMessageNamesTheDisconnectedKeyboardAndKeepsOtherRules() throws {
        let named = try XCTUnwrap(ServiceLifecycleCoordinator.capsPausedMessage(disconnected: "cl80", setupOff: false))
        XCTAssertTrue(named.hasPrefix("cl80 was disconnected."))
        XCTAssertTrue(named.contains("other rules keep working"))
        XCTAssertTrue(named.contains("Settings → Status → Caps Lock remapping"))
        let unchosen = try XCTUnwrap(ServiceLifecycleCoordinator.capsPausedMessage(disconnected: nil, setupOff: false))
        XCTAssertFalse(unchosen.contains("disconnected"))
        XCTAssertTrue(unchosen.contains("Caps Lock rules are paused"))
        XCTAssertNil(ServiceLifecycleCoordinator.capsPausedMessage(disconnected: "cl80", setupOff: true),
                     "Turning Caps Lock setup off is the user's choice; Settings already says so")
    }

    func testStoppedStatusSaysWhyWhenItKnows() {
        XCTAssertEqual(StatusSettingsTabView.stoppedMessage(lastError: nil), "Remapping is stopped. Use the switch above to turn it on.")
        XCTAssertEqual(StatusSettingsTabView.stoppedMessage(lastError: "Remapping stopped. Original keyboard input remains available."),
                       "Remapping stopped. Original keyboard input remains available.",
                       "The reason stands alone, with no prefix that repeats it")
        XCTAssertEqual(StatusSettingsTabView.stoppedMessage(lastError: "Keyboard cleanup is still finishing."),
                       "Remapping is stopped. Keyboard cleanup is still finishing.",
                       "A reason that does not say remapping stopped keeps the lead-in")
        for earlier in [nil, "Keyboard cleanup is still finishing."] {
            XCTAssertEqual(StatusSettingsTabView.stoppedMessage(refusal: "Edit the configuration.", lastError: earlier),
                           "Edit the configuration.", "The switch can't get past a refusal")
        }
    }
}
