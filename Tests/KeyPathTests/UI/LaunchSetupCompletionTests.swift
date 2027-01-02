@testable import KeyPathAppKit
import XCTest

/// Air, 2026-10-18 12:14: launched while locked, the runtime waited for Secure
/// Input to end and the wizard was suppressed, but the splash fallback treated
/// "runtime not yet running" as incomplete setup and never hid the splash.
@MainActor
final class LaunchSetupCompletionTests: KeyPathTestCase {
    func testPendingRuntimeRecoveryCountsAsCompletedSetup() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(runtimeReady: false, runtimeRecoveryPending: true, stoppedOnPurpose: false, startRefused: false))
    }

    func testReadyRuntimeCompletesSetupAndStoppedRuntimeDoesNot() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(runtimeReady: true, runtimeRecoveryPending: false, stoppedOnPurpose: false, startRefused: false))
        XCTAssertFalse(AppDelegate.initialSetupComplete(runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: false, startRefused: false))
    }

    func testAnEmergencyStopThatFailedDoesNotSayItWorked() async {
        let worked = await AppDelegate.emergencyStop { true }
        let failed = await AppDelegate.emergencyStop { false }
        XCTAssertTrue(worked.worked)
        XCTAssertFalse(failed.worked)
        XCTAssertNotEqual(worked.title, failed.title)
        XCTAssertTrue(failed.body.contains("may still be on"))
    }

    /// Reopening KeyPath while it was off opened setup and hid the on-screen keyboard.
    func testKeyPathTurnedOffOrPausedIsStillSetUp() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(
            runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: true, startRefused: false
        ))
    }

    /// Settings opened at Status, which says why, and then setup opened over it.
    func testARefusedConfigurationOpensStatusAndNotSetup() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(
            runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: false, startRefused: true
        ))
        XCTAssertTrue(AppDelegate.opensStatusForRefusal(launchedAsLoginItem: false))
        XCTAssertFalse(AppDelegate.opensStatusForRefusal(launchedAsLoginItem: true), "Nobody asked for a window.")
    }

    /// "Fix it" and "1 Issue" opened setup, which has nothing to offer when Caps Lock can't be put back.
    func testCapsLockThatCannotBePutBackOpensStatusUntilItIs() async {
        let lifecycle = RuntimeCoordinator().serviceLifecycleCoordinator
        XCTAssertEqual(StoppedRemappingHelp.place(lifecycle: lifecycle), .setup)
        lifecycle.testSessionCapsRecovery = { throw SessionCapsMappingLease.Refusal.mutationUncertain }
        _ = await lifecycle.restoreSessionCaps(for: nil)
        XCTAssertEqual(StoppedRemappingHelp.place(lifecycle: lifecycle), .status)
        XCTAssertEqual(lifecycle.knownStartRefusal, lifecycle.startRefusal(), "The menu bar and Status draw this one")
        lifecycle.testSessionCapsRecovery = {}
        _ = await lifecycle.restoreSessionCaps(for: nil)
        XCTAssertEqual(StoppedRemappingHelp.place(lifecycle: lifecycle), .setup)
    }
}
