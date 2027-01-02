@testable import KeyPathAppKit
import XCTest

/// Air, 2026-10-18 12:14: launched while locked, the runtime waited for Secure
/// Input to end and the wizard was suppressed, but the splash fallback treated
/// "runtime not yet running" as incomplete setup and never hid the splash.
@MainActor
final class LaunchSetupCompletionTests: XCTestCase {
    func testPendingRuntimeRecoveryCountsAsCompletedSetup() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(runtimeReady: false, runtimeRecoveryPending: true, stoppedOnPurpose: false, configurationRefused: false))
    }

    func testReadyRuntimeCompletesSetupAndStoppedRuntimeDoesNot() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(runtimeReady: true, runtimeRecoveryPending: false, stoppedOnPurpose: false, configurationRefused: false))
        XCTAssertFalse(AppDelegate.initialSetupComplete(runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: false, configurationRefused: false))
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
            runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: true, configurationRefused: false
        ))
    }

    /// Settings opened at Status, which says why, and then setup opened over it.
    func testARefusedConfigurationOpensStatusAndNotSetup() {
        XCTAssertTrue(AppDelegate.initialSetupComplete(
            runtimeReady: false, runtimeRecoveryPending: false, stoppedOnPurpose: false, configurationRefused: true
        ))
        XCTAssertTrue(AppDelegate.opensStatusForRefusal(launchedAsLoginItem: false))
        XCTAssertFalse(AppDelegate.opensStatusForRefusal(launchedAsLoginItem: true), "Nobody asked for a window.")
    }
}
