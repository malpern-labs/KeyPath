import KeyPathCore
@testable import KeyPathInstallationWizard
import KeyPathPermissions
import KeyPathWizardCore
import XCTest

@MainActor
final class WizardAccessibilityRefreshTests: XCTestCase {
    func testGrantRoutesDirectlyFromOldDenialToServiceThenStopsPolling() async throws {
        let view = try makeView()
        let machine = view.stateMachine
        let fresh = inspection(runtime: .unknown)
        var calls = 0
        machine.stateDetector = { [unowned machine] in
            calls += 1
            XCTAssertEqual(machine.currentPage, .accessibility)
            XCTAssertEqual(machine.wizardIssues.first?.identifier, .permission(.keyPathAccessibility))
            return fresh
        }

        _ = await view.refreshAfterAccessibilityGrant()
        _ = await view.refreshAfterAccessibilityGrant()

        XCTAssertEqual(calls, 1)
        XCTAssertEqual(machine.currentPage, .service)
        XCTAssertEqual(machine.lastVisitedPage, .accessibility)
        XCTAssertEqual(machine.wizardIssues.first?.identifier, .daemon)
        XCTAssertFalse(machine.userInteractionMode)
    }

    func testRepeatedWorkerDenialKeepsRelaunchGuidanceUntilRecovery() async throws {
        let view = try makeView()
        let machine = view.stateMachine
        let denied = inspection(runtime: .denied)
        machine.stateDetector = { denied }
        for _ in 0 ..< 3 {
            let snapshot = await view.refreshAfterAccessibilityGrant()
            XCTAssertEqual(snapshot?.accessibility, .granted)
            XCTAssertEqual(snapshot?.runtimeKeyAccess.status, .denied)
            XCTAssertEqual(machine.wizardIssues.first?.identifier, .permission(.runtimeKeyAccess))
            XCTAssertEqual(machine.currentPage, .accessibility)
            XCTAssertNil(machine.lastVisitedPage)
        }

        let ready = inspection()
        machine.stateDetector = { ready }
        _ = await view.refreshAfterAccessibilityGrant()
        XCTAssertEqual(machine.currentPage, .summary)
        XCTAssertEqual(machine.wizardState, .active)
        XCTAssertTrue(machine.wizardIssues.isEmpty)
    }

    func testStaleAndFailedInspectionsKeepLastEvidenceAndCanRetry() async throws {
        let view = try makeView()
        let machine = view.stateMachine
        let version = machine.stateVersion
        for result in [inspection(timestamp: .distantPast), inspection(capture: .failed),
                       inspection(capture: .timedOut), inspection(capture: .cancelled)]
        {
            machine.stateDetector = { result }
            let snapshot = await view.refreshAfterAccessibilityGrant()
            XCTAssertNil(snapshot)
            XCTAssertEqual(machine.stateVersion, version)
            XCTAssertEqual(machine.currentPage, .accessibility)
        }

        let retry = inspection(runtime: .error("Unavailable"))
        machine.stateDetector = { retry }
        _ = await view.refreshAfterAccessibilityGrant()
        XCTAssertEqual(machine.currentPage, .service)
    }

    func testNewerInspectionSupersedesReadyResult() async throws {
        let view = try makeView()
        let machine = view.stateMachine
        let ready = inspection()
        machine.stateDetector = { [unowned machine] in
            machine.inspectionRequestID = UUID()
            return ready
        }
        let snapshot = await view.refreshAfterAccessibilityGrant()
        XCTAssertNil(snapshot)
        XCTAssertEqual(machine.currentPage, .accessibility)
        XCTAssertEqual(machine.wizardIssues.first?.identifier, .permission(.keyPathAccessibility))
    }

    func testPollRequiresAnAppGrantAndReservesRelaunchForConfirmedWorkerDenial() throws {
        for status: PermissionOracle.Status in [.unknown, .error("Unavailable"), .granted] {
            let poll = try XCTUnwrap(inspection(runtime: status).permissions)
            XCTAssertTrue(WizardAccessibilityPage.shouldInspectAfterPoll(poll))
        }
        for result in [inspection(app: .denied), inspection(app: .unknown), inspection(runtime: .denied)] {
            let poll = try XCTUnwrap(result.permissions)
            XCTAssertFalse(WizardAccessibilityPage.shouldInspectAfterPoll(poll))
        }
    }

    private func makeView() throws -> InstallationWizardView {
        let fixture = try IsolatedPreferenceDefaults()
        let view = InstallationWizardView(
            onboardingDefaults: fixture.defaults,
            postStartStateDetector: { fatalError("No service launch expected") },
            dismissHandler: { XCTFail("A permission check must not dismiss Setup") }
        )
        view.stateMachine.currentPage = .accessibility
        view.stateMachine.updateWizardState(from: inspection(app: .denied))
        return view
    }

    private func inspection(
        app: PermissionOracle.Status = .granted,
        runtime: PermissionOracle.Status = .granted,
        timestamp: Date = Date(),
        capture: SystemSnapshotCaptureStatus = .complete
    ) -> SystemStateResult {
        let permissions = PermissionOracle.Snapshot(
            accessibility: app,
            runtimeKeyAccess: .init(status: runtime, source: "test", confidence: .high, timestamp: timestamp),
            timestamp: timestamp
        )
        let (state, issues) = SystemInspector.inspect(context: SystemContext(
            permissions: permissions,
            services: HealthStatus(kanataProcessRunning: true, kanataTCPResponding: true,
                                   kanataRunning: true, kanataInputCaptureReady: true),
            conflicts: .empty,
            components: ComponentStatus(kanataBinaryInstalled: true, requiredRuntimePayloadPresent: true),
            system: EngineSystemInfo(macOSVersion: "27.0"), timestamp: timestamp
        ))
        return SystemStateResult(state: state, issues: issues, autoFixActions: [],
                                 detectionTimestamp: timestamp, captureStatus: capture, permissions: permissions)
    }
}
