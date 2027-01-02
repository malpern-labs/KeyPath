@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathInstallationWizard
import KeyPathPermissions
@testable import KeyPathWizardCore
@preconcurrency import XCTest

@MainActor
final class ServiceLifecycleCoordinatorTests: KeyPathTestCase {
    private var coordinator: ServiceLifecycleCoordinator!
    private var capturedErrors: [String?] = []
    private var capturedWarnings: [String?] = []
    private var stateChangeCount = 0

    override func tearDown() async throws {
        coordinator?.testSessionStart = nil
        coordinator?.testSessionStop = nil
        try await super.tearDown()
    }

    override func setUp() async throws {
        try await super.setUp()
        coordinator = ServiceLifecycleCoordinator()
        capturedErrors = []
        capturedWarnings = []
        stateChangeCount = 0

        coordinator.onError = { [unowned self] error in
            capturedErrors.append(error)
        }
        coordinator.onWarning = { [unowned self] warning in
            capturedWarnings.append(warning)
        }
        coordinator.onStateChanged = { [unowned self] in
            stateChangeCount += 1
        }
    }

    /// A later crash must show as a fault, so any start forgets the choice.
    func testTurnedOffLastsUntilTheNextStart() async {
        coordinator.testSessionStart = { _ in true }
        coordinator.testSessionStop = { true }
        _ = await coordinator.startKanata()
        XCTAssertFalse(coordinator.isTurnedOff)

        _ = await coordinator.turnOff(reason: "Test")
        XCTAssertTrue(coordinator.isTurnedOff)
        XCTAssertFalse(coordinator.sessionWantsRunning)

        _ = await coordinator.startKanata()
        XCTAssertFalse(coordinator.isTurnedOff)
        _ = await coordinator.turnOff(reason: "Test")
        _ = await coordinator.restartKanata()
        XCTAssertFalse(coordinator.isTurnedOff)
    }

    /// A stop that fails leaves the session owned and running. Cleanup may end it later.
    func testAFailedTurnOffShowsOffOnlyOnceTheSessionEnds() async {
        coordinator.testSessionStop = { false }
        coordinator.sessionNonce = "still-running"
        let stopped = await coordinator.turnOff(reason: "Test")
        XCTAssertFalse(stopped)
        XCTAssertFalse(coordinator.isTurnedOff)
        coordinator.sessionNonce = nil
        XCTAssertTrue(coordinator.isTurnedOff)
    }

    func testAStartRefusedBeforeItBeginsKeepsTurnedOff() async {
        coordinator.testSessionStop = { true }
        _ = await coordinator.turnOff(reason: "Test")
        let coordinator = coordinator!
        let started = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.startKanata()
        }.value
        XCTAssertFalse(started)
        XCTAssertTrue(coordinator.isTurnedOff)
    }

    func testPausingOrQuittingIsNotTurningOff() async {
        coordinator.testSessionStart = { _ in true }
        coordinator.testSessionStop = { true }
        _ = await coordinator.startKanata()
        _ = await coordinator.stopKanata(reason: "Recording pause")
        XCTAssertFalse(coordinator.isTurnedOff)
    }

    func testValidationUpdatesTrackWorkerHealthAndRecoveryRevision() async {
        let initial = XCTestExpectation(description: "initial stopped state")
        let ready = XCTestExpectation(description: "worker became ready")
        let lost = XCTestExpectation(description: "worker stopped")
        let recovery = XCTestExpectation(description: "recovery changed while stopped")
        let events = coordinator.runtimeValidationUpdates()
        let collector = Task {
            var states: [ServiceLifecycleCoordinator.RuntimeValidationState] = []
            for await state in events {
                states.append(state)
                switch states.count {
                case 1: initial.fulfill()
                case 2: ready.fulfill()
                case 3: lost.fulfill()
                case 4: recovery.fulfill()
                default: break
                }
            }
            return states
        }
        defer { collector.cancel() }

        let initialResult = await XCTWaiter.fulfillment(of: [initial], timeout: 120)
        XCTAssertEqual(initialResult, .completed)
        let report = SessionRuntimeReport(nonce: "owned", pid: 100, uid: 501, state: .running,
                                          accessibility: true, effectiveInputAccess: true, tapActive: true,
                                          inputCount: 1, outputCount: 1, timestamp: Date())
        coordinator.publishRuntimeValidationState(report: report)
        let readyResult = await XCTWaiter.fulfillment(of: [ready], timeout: 120)
        XCTAssertEqual(readyResult, .completed)

        coordinator.publishRuntimeValidationState(report: report)
        coordinator.publishRuntimeValidationState(report: nil)
        let lostResult = await XCTWaiter.fulfillment(of: [lost], timeout: 120)
        XCTAssertEqual(lostResult, .completed)

        coordinator.sessionWakeRecoveryRevision += 1
        coordinator.notifyStateChanged()
        let recoveryResult = await XCTWaiter.fulfillment(of: [recovery], timeout: 120)
        XCTAssertEqual(recoveryResult, .completed)

        coordinator.notifyStateChanged()
        _ = coordinator.runtimeValidationUpdates()
        let states = await collector.value
        XCTAssertEqual(states, [
            .init(isHealthy: false, recoveryRevision: 0),
            .init(isHealthy: true, recoveryRevision: 0),
            .init(isHealthy: false, recoveryRevision: 0),
            .init(isHealthy: false, recoveryRevision: 1),
        ])
    }

    func testSessionShutdownNeverSignalsBroadcastOrProcessGroupTargets() {
        for signal in [SIGTERM, SIGKILL] {
            var sent: [Int32] = []
            for invalidPID: Int32 in [-1, 0, -42] {
                let accepted = ServiceLifecycleCoordinator.signalSessionProcess(
                    pid: invalidPID, signal: signal,
                    send: { pid, _ in sent.append(pid); return 0 }
                )
                XCTAssertFalse(accepted)
            }
            XCTAssertTrue(sent.isEmpty)
            XCTAssertTrue(ServiceLifecycleCoordinator.signalSessionProcess(
                pid: 12345, signal: signal,
                send: { pid, actualSignal in
                    sent.append(pid)
                    XCTAssertEqual(actualSignal, signal)
                    return 0
                }
            ))
            XCTAssertEqual(sent, [12345])
        }
    }

    func testCapsSelectionChangeRestartsARuntimeThatWasRunning() async {
        coordinator.testSessionConfigurationValidation = { .valid }
        var launches = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        coordinator.testSessionStop = { true }
        defer {
            coordinator.testSessionStart = nil
            coordinator.testSessionStop = nil
        }
        _ = await coordinator.startKanata()
        XCTAssertTrue(coordinator.sessionWantsRunning)
        let launchesBefore = launches

        for verify in [{}, { throw SessionCapsRuntimeSupport.Refusal.selection }] as [@Sendable () async throws -> Void] {
            _ = await coordinator.changeCapsSelection(verify: verify, commit: {})
            XCTAssertFalse(coordinator.sessionWantsRunning, "The change releases the Caps lease first")
            await coordinator.resumeAfterCapsSelectionChange()
            XCTAssertTrue(coordinator.sessionWantsRunning, "Committed or refused, remapping comes back")
        }
        XCTAssertEqual(launches, launchesBefore + 2)

        // A runtime that was stopped stays stopped.
        _ = await coordinator.stopKanata(reason: "Test")
        _ = await coordinator.changeCapsSelection(verify: {}, commit: {})
        await coordinator.resumeAfterCapsSelectionChange()
        XCTAssertFalse(coordinator.sessionWantsRunning)

        // So does one that the person turned off while the change was being made.
        _ = await coordinator.startKanata()
        let coordinator = coordinator!
        var turnedOff: Task<Bool, Never>?
        _ = await coordinator.changeCapsSelection(verify: {
            // Turning off waits for the change to end, so do not wait for it in here.
            await MainActor.run { turnedOff = Task { @MainActor in await coordinator.turnOff(reason: "person") } }
            await Task { @MainActor in }.value
        }, commit: {})
        _ = await turnedOff?.value
        await coordinator.resumeAfterCapsSelectionChange()
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testCapsSelectionRefusalPreservesConsentAndRequiresSuccessfulCleanup() async {
        var commits = 0
        var verifications = 0
        coordinator.testSessionStop = { false }
        defer { coordinator.testSessionStop = nil }
        let stopped = await coordinator.changeCapsSelection(verify: {}, commit: { commits += 1 })
        XCTAssertFalse(stopped)
        XCTAssertEqual(commits, 0)
        coordinator.testSessionStop = { true }
        let refused = await coordinator.changeCapsSelection(verify: { throw SessionCapsRuntimeSupport.Refusal.selection }, commit: { commits += 1 })
        XCTAssertFalse(refused)
        XCTAssertEqual(commits, 0)
        let changed = await coordinator.changeCapsSelection(verify: {}, commit: { commits += 1; verifications += 1 })
        XCTAssertTrue(changed)
        XCTAssertEqual(commits, 1)
        XCTAssertEqual(verifications, 1)
        XCTAssertFalse(coordinator.sessionWantsRunning)
        coordinator.setUpdatePreparationActive(true)
        let updating = await coordinator.changeCapsSelection(verify: {}, commit: { commits += 1 })
        XCTAssertFalse(updating)
        XCTAssertEqual(commits, 1)
    }

    func testUpdatePreparationRefusesQueuedAndNewStartsUntilReleased() async throws {
        coordinator.testSessionConfigurationValidation = { .valid }
        var launches = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        defer { coordinator.testSessionStart = nil }
        let coordinator = coordinator!
        let generation = coordinator.sessionIntentGeneration
        let blocker = Task { @MainActor in
            try await coordinator.sessionOperationGate.withOperation { _ in
                let start = Task { @MainActor in await coordinator.startKanata() }
                while await coordinator.sessionIntentGeneration == generation {
                    await Task.yield()
                }
                await coordinator.setUpdatePreparationActive(true)
                return start
            }
        }
        let queued = try await blocker.value
        let queuedResult = await queued.value
        XCTAssertFalse(queuedResult)
        let started = await coordinator.startKanata()
        let restarted = await coordinator.restartKanata()
        let resumed = await coordinator.resumeSessionRuntime(expectedGeneration: coordinator.sessionIntentGeneration)
        XCTAssertFalse(started)
        XCTAssertFalse(restarted)
        XCTAssertFalse(resumed)
        XCTAssertEqual(launches, 0)
        coordinator.setUpdatePreparationActive(false)
        let retry = await coordinator.startKanata()
        XCTAssertTrue(retry)
        XCTAssertEqual(launches, 1)
    }

    func testTerminationPreparationSurvivesUpdateAbortAndRefusesQueuedStartsButAllowsStop() async throws {
        coordinator.testSessionConfigurationValidation = { .valid }
        var launches = 0, stops = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        coordinator.testSessionStop = { stops += 1; return true }
        defer {
            coordinator.testSessionStart = nil
            coordinator.testSessionStop = nil
        }
        let coordinator = coordinator!
        let generation = coordinator.sessionIntentGeneration
        let blocker = Task { @MainActor in
            try await coordinator.sessionOperationGate.withOperation { _ in
                let start = Task { @MainActor in await coordinator.startKanata() }
                while await coordinator.sessionIntentGeneration == generation {
                    await Task.yield()
                }
                await coordinator.setTerminationPreparationActive(true)
                let heldGeneration = await coordinator.sessionIntentGeneration
                await coordinator.setTerminationPreparationActive(true)
                let repeatedGeneration = await coordinator.sessionIntentGeneration
                XCTAssertEqual(heldGeneration, repeatedGeneration)
                await coordinator.setUpdatePreparationActive(true)
                await coordinator.setUpdatePreparationActive(false)
                return start
            }
        }
        let queued = try await blocker.value
        let queuedResult = await queued.value
        XCTAssertFalse(queuedResult)
        let started = await coordinator.startKanata()
        let restarted = await coordinator.restartKanata()
        let resumed = await coordinator.resumeSessionRuntime(expectedGeneration: coordinator.sessionIntentGeneration)
        XCTAssertFalse(started)
        XCTAssertFalse(restarted)
        XCTAssertFalse(resumed)
        XCTAssertEqual(launches, 0)
        let stopped = await coordinator.stopKanata(reason: "Termination cleanup")
        XCTAssertTrue(stopped)
        XCTAssertEqual(stops, 1)
        coordinator.setTerminationPreparationActive(false)
        let retry = await coordinator.startKanata()
        XCTAssertTrue(retry)
        XCTAssertEqual(launches, 1)
    }

    func testUpdateHoldSurvivesCancelledTermination() async {
        coordinator.testSessionConfigurationValidation = { .valid }
        var launches = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        defer { coordinator.testSessionStart = nil }
        coordinator.setUpdatePreparationActive(true)
        coordinator.setTerminationPreparationActive(true)
        coordinator.setTerminationPreparationActive(false)
        let blocked = await coordinator.startKanata()
        XCTAssertFalse(blocked)
        XCTAssertEqual(launches, 0)
        coordinator.setUpdatePreparationActive(false)
        let started = await coordinator.startKanata()
        XCTAssertTrue(started)
        XCTAssertEqual(launches, 1)
    }

    func testRecoveryRefusalSurvivesNoWorkerStartAndRestartThenClearsOnRecovery() async {
        coordinator.testSessionConfigurationValidation = { .valid }
        coordinator.testSessionStart = nil
        coordinator.testSessionStop = nil
        var recoveries = 0
        coordinator.testSessionCapsRecovery = {
            recoveries += 1
            throw SessionCapsMappingLease.Refusal.mutationUncertain
        }
        let started = await coordinator.startKanata(reason: "retained marker")
        XCTAssertFalse(started)
        let restarted = await coordinator.restartKanata(reason: "retained marker retry")
        XCTAssertFalse(restarted)
        XCTAssertEqual(recoveries, 2)
        XCTAssertNil(coordinator.currentSessionReport())
        XCTAssertFalse(coordinator.isStartingKanata)
        let grace = await coordinator.isInTransientRuntimeStartupWindow()
        XCTAssertFalse(grace)
        let status = await coordinator.currentRuntimeStatus()
        guard case let .failed(reason) = status else { return XCTFail("Recovery failure became stopped") }
        XCTAssertTrue(reason.contains("recovery record was retained"))
        XCTAssertEqual(capturedErrors.compactMap { $0 }.last, reason)
        XCTAssertGreaterThanOrEqual(stateChangeCount, 2)

        coordinator.testSessionCapsRecovery = {}
        let recovered = await coordinator.restoreSessionCaps(for: nil)
        XCTAssertTrue(recovered)
        XCTAssertNil(coordinator.recoveryRefusalForStartup)
        let cleared = await coordinator.currentRuntimeStatus()
        XCTAssertEqual(cleared, .stopped)
    }

    func testUnsupportedConfigurationRefusesBeforeLaunchAndPersistsFailure() async {
        var launches = 0
        coordinator.testSessionConfigurationValidation = { .invalid(reason: "Caps Lock remapping is not supported by the session engine") }
        coordinator.testSessionStart = { _ in launches += 1; return true }
        let admissionResult1 = await coordinator.startKanata(reason: "unsupported config")
        XCTAssertFalse(admissionResult1)
        XCTAssertEqual(launches, 0)
        XCTAssertFalse(coordinator.isStartingKanata)
        let admissionResult2 = await coordinator.isInTransientRuntimeStartupWindow()
        XCTAssertFalse(admissionResult2)
        guard case let .failed(reason) = await coordinator.currentRuntimeStatus() else {
            return XCTFail("The refusal must survive absence of a worker report")
        }
        XCTAssertTrue(reason.contains("Caps Lock remapping is not supported by the session engine"))
        XCTAssertTrue(reason.contains("Edit the configuration"))
        XCTAssertTrue(reason.contains("existing rules were preserved"))
    }

    /// Phase 4e: the refusal names the rule the engine blames, in front of
    /// the validator's reason, everywhere the coordinator renders it.
    func testRefusalIsAttributedToTheRuleTheEngineBlames() async {
        coordinator.testSessionConfigurationValidation = { .invalid(reason: "unsupported output key volu") }
        coordinator.admissionAttribution = { ["Louder sends volu, which the current backend can't send."] }
        var surfaced: String?
        coordinator.onError = { surfaced = $0 }
        coordinator.testSessionStart = { _ in XCTFail("must not launch"); return true }
        let started = await coordinator.startKanata(reason: "unsupported config")
        XCTAssertFalse(started)
        let expected = "KeyPath cannot run this configuration. Louder sends volu, which the current backend can't send. "
            + "Turn that rule off or change it, then retry; existing rules were preserved. (Validator: unsupported output key volu.)"
        XCTAssertEqual(surfaced, expected)
        XCTAssertEqual(coordinator.sessionConfigurationRefusal, expected)
        guard case let .failed(reason) = await coordinator.currentRuntimeStatus() else { return XCTFail("expected failed") }
        XCTAssertEqual(reason, expected)
    }

    func testValidRetryClearsConfigurationRefusal() async {
        coordinator.testSessionConfigurationValidation = { .invalid(reason: "unsupported action") }
        let admissionResult3 = await coordinator.startKanata()
        XCTAssertFalse(admissionResult3)
        coordinator.testSessionConfigurationValidation = { .valid }
        var launches = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        let admissionResult4 = await coordinator.startKanata(reason: "corrected config")
        XCTAssertTrue(admissionResult4)
        XCTAssertEqual(launches, 1)
        XCTAssertNil(coordinator.sessionConfigurationRefusal)
        XCTAssertEqual(coordinator.sessionConfigurationAdmission, .valid)
    }

    func testUnavailableValidationIsNotUnsupportedConfiguration() async {
        coordinator.testSessionConfigurationValidation = { .unavailable(reason: "bridge library missing") }
        var launches = 0
        coordinator.testSessionStart = { _ in launches += 1; return true }
        let admissionResult5 = await coordinator.startKanata()
        XCTAssertFalse(admissionResult5)
        XCTAssertEqual(launches, 0)
        XCTAssertNil(coordinator.sessionConfigurationRefusal)
        let admissionResult6 = await coordinator.isInTransientRuntimeStartupWindow()
        XCTAssertFalse(admissionResult6, "Completed validation refusal has no pending session start")
        guard case let .failed(reason) = await coordinator.currentRuntimeStatus() else {
            return XCTFail("Validation coverage failure must remain visible")
        }
        XCTAssertTrue(reason.contains("validation is unavailable"))
        XCTAssertFalse(reason.contains("cannot run"))
    }

    func testInvalidRestartPreservesOwnedRunningTapUntilExplicitStop() async {
        let report = SessionRuntimeReport(nonce: "owned", pid: 100, uid: 501, state: .running,
                                          accessibility: true, effectiveInputAccess: true, tapActive: true,
                                          inputCount: 1, outputCount: 1, timestamp: Date())
        coordinator.testSessionCurrentReport = { report }
        var validations = 0, stops = 0
        coordinator.testSessionConfigurationValidation = { validations += 1; return .invalid(reason: "edited config unsupported") }
        coordinator.testSessionStop = { stops += 1; return true }
        let admissionResult7 = await coordinator.restartKanata(reason: "invalid edit")
        XCTAssertFalse(admissionResult7)
        XCTAssertEqual(stops, 0)
        let liveStatus = await coordinator.currentRuntimeStatus()
        XCTAssertEqual(liveStatus, .running(pid: 100))
        XCTAssertNil(coordinator.configurationRefusalForStartup())
        XCTAssertEqual(validations, 1, "Readiness must use the owned live tap rather than reparsing edited input")
        let admissionResult8 = await coordinator.stopKanata(reason: "explicit stop")
        XCTAssertTrue(admissionResult8)
        XCTAssertEqual(stops, 1, "Refusal must not bypass owned stop/restore admission")
    }

    func testRejectedStartAndRestartTransferRetainedTapSupervisionToLatestIntent() async {
        let report = SessionRuntimeReport(nonce: "owned", pid: 100, uid: 501, state: .running,
                                          accessibility: true, effectiveInputAccess: true, tapActive: true,
                                          inputCount: 1, outputCount: 1, timestamp: Date())
        coordinator.testSessionCurrentReport = { report }
        coordinator.testSessionConfigurationValidation = { .valid }
        coordinator.testSessionRunningReadiness = { true }
        var supervised: [UInt64] = []
        coordinator.testSessionSupervisionStarted = { supervised.append($0) }
        coordinator.testSessionStart = nil
        let adopted = await coordinator.startKanata(reason: "adopt existing tap")
        XCTAssertTrue(adopted)
        XCTAssertEqual(supervised, [1])

        var starts = 0, stops = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.testSessionStop = { stops += 1; return true }
        coordinator.testSessionConfigurationValidation = { .invalid(reason: "edited config unsupported") }
        let refusedStart = await coordinator.startKanata(reason: "invalid edited start")
        let refusedRestart = await coordinator.restartKanata(reason: "invalid edited restart")
        XCTAssertFalse(refusedStart)
        XCTAssertFalse(refusedRestart)
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(stops, 0)
        XCTAssertEqual(supervised, [1, 2, 3], "Each rejected intent must retain supervision of the owned tap")
        XCTAssertEqual(supervised.last, coordinator.sessionIntentGeneration)
        XCTAssertFalse(coordinator.sessionStartIsCurrent(1), "Never roll back a rejected intent")
        XCTAssertTrue(coordinator.sessionStartIsCurrent(3))

        let stopped = await coordinator.stopKanata(reason: "explicit stop supersedes refusal")
        XCTAssertTrue(stopped)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(coordinator.sessionStartIsCurrent(3))
        XCTAssertEqual(supervised, [1, 2, 3], "A stop must not rebind running supervision")
    }

    func testRejectedConfigurationRetainsSupervisionWithoutCurrentHeartbeat() async {
        // The supervisor seam observes transfer before production checks the
        // retained application/nonce. A missing report must not suppress it.
        coordinator.testSessionCurrentReport = { nil }
        coordinator.testSessionConfigurationValidation = { .valid }
        coordinator.testSessionRunningReadiness = { true }
        var supervised: [UInt64] = []
        coordinator.testSessionSupervisionStarted = { supervised.append($0) }
        coordinator.testSessionStart = nil
        let adopted = await coordinator.startKanata(reason: "adopt retained ownership")
        XCTAssertTrue(adopted)

        var starts = 0, stops = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.testSessionStop = { stops += 1; return true }
        coordinator.testSessionConfigurationValidation = { .invalid(reason: "unsupported edit") }
        let refusedStart = await coordinator.startKanata()
        let refusedRestart = await coordinator.restartKanata()
        XCTAssertFalse(refusedStart)
        XCTAssertFalse(refusedRestart)
        XCTAssertEqual(supervised, [1, 2, 3], "Stale or terminal workers still need cleanup under current intent")
        XCTAssertEqual(supervised.last, coordinator.sessionIntentGeneration)
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(stops, 0)
    }

    func testOwnedRuntimeEvidenceWinsWhenCapabilityProbeFinishesLater() async {
        let deniedProbe = PermissionOracle.RuntimeKeyAccess(
            status: .denied, source: "earlier-capability-probe", confidence: .high, timestamp: Date()
        )
        for probeResult: PermissionOracle.RuntimeKeyAccess? in [nil, deniedProbe] {
            var ownedReport: SessionRuntimeReport?
            var probes = 0
            coordinator.testSessionCurrentReport = { ownedReport }
            coordinator.testSessionCapabilityProbe = {
                probes += 1
                await Task.yield()
                ownedReport = SessionRuntimeReport(
                    nonce: "owned-after-probe-start", pid: 100, uid: 501, state: .running,
                    accessibility: true, effectiveInputAccess: true, tapActive: true,
                    inputCount: 0, outputCount: 0, timestamp: Date()
                )
                return probeResult
            }
            let permissions = await coordinator.sessionRuntimeKeyAccess()
            XCTAssertEqual(probes, 1)
            XCTAssertEqual(permissions?.status, .granted)
            XCTAssertNotEqual(permissions?.source, deniedProbe.source)
        }
    }

    func testShutdownAndUpdateSuppressCapabilityLaunchesUntilBothHoldsEnd() async {
        var probes = 0
        coordinator.testSessionCapabilityProbe = { probes += 1; return nil }
        coordinator.setTerminationPreparationActive(true)
        coordinator.setUpdatePreparationActive(true)
        _ = await coordinator.sessionRuntimeKeyAccess()
        coordinator.setUpdatePreparationActive(false)
        _ = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertEqual(probes, 0)
        coordinator.setTerminationPreparationActive(false)
        _ = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertEqual(probes, 1)
    }

    func testUninstallStopDrainsExistingCapabilityProbeAndBlocksLaterProbes() async {
        let coordinator = coordinator!
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var events: [String] = []
        coordinator.testSessionCapabilityProbe = {
            events.append("probe-start")
            entered.continuation.yield(())
            for await _ in release.stream {
                break
            }
            events.append("probe-end")
            return nil
        }
        coordinator.testSessionStop = { events.append("stop"); return true }
        defer { coordinator.testSessionStop = nil }
        let probe = Task { await coordinator.sessionRuntimeKeyAccess() }
        for await _ in entered.stream {
            break
        }
        coordinator.setTerminationPreparationActive(true)
        let stop = Task { await coordinator.stopKanata(reason: "Uninstall KeyPath") }
        _ = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertEqual(events, ["probe-start"])
        release.continuation.yield(())
        _ = await probe.value
        let stopped = await stop.value
        XCTAssertTrue(stopped)
        XCTAssertEqual(events, ["probe-start", "probe-end", "stop"])
        _ = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertEqual(events, ["probe-start", "probe-end", "stop"])
    }

    func testMissingOwnedEvidenceDoesNotUpgradeCapabilityProbeResult() async {
        coordinator.testSessionCurrentReport = { nil }
        coordinator.testSessionCapabilityProbe = { await Task.yield(); return nil }
        let unavailable = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertNil(unavailable)

        let deniedProbe = PermissionOracle.RuntimeKeyAccess(
            status: .denied, source: "current-capability-probe", confidence: .high, timestamp: Date()
        )
        coordinator.testSessionCapabilityProbe = { await Task.yield(); return deniedProbe }
        let denied = await coordinator.sessionRuntimeKeyAccess()
        XCTAssertEqual(denied?.status, .denied)
        XCTAssertEqual(denied?.source, deniedProbe.source)
    }

    // MARK: - Session lifecycle routing

    func testStartUsesSessionOwnerWithoutPrivilegedFallbackOnFailure() async {
        var reasons: [String] = []
        coordinator.testSessionStart = { reason in
            reasons.append(reason)
            XCTAssertTrue(self.coordinator.isStartingKanata)
            return false
        }
        let started = await coordinator.startKanata(reason: "session failure")
        XCTAssertFalse(started)
        XCTAssertEqual(reasons, ["session failure"])
        XCTAssertFalse(coordinator.isStartingKanata)
    }

    func testValidationUsesSessionStart() async {
        var reasons: [String] = []
        coordinator.testSessionStart = { reason in
            reasons.append(reason)
            return false
        }
        await coordinator.startKanataWithValidation()
        XCTAssertEqual(reasons, ["Session validation start"])
    }

    func testStopUsesOnlySessionOwner() async {
        coordinator.testSessionStop = {
            self.coordinator.onStateChanged?()
            return true
        }
        let stopped = await coordinator.stopKanata(reason: "test")
        XCTAssertTrue(stopped)
        XCTAssertGreaterThan(stateChangeCount, 0)
    }

    // MARK: - Stop

    func testStopNotifiesStateChange() async {
        coordinator.testSessionStop = { self.coordinator.onStateChanged?(); return true }
        let result = await coordinator.stopKanata(reason: "test")

        XCTAssertTrue(result)
        XCTAssertGreaterThan(stateChangeCount, 0)
    }

    // MARK: - Intentional-transition gate (#625)

    func testNotInIntentionalTransitionWhenIdle() {
        XCTAssertFalse(coordinator.isIntentionalTransitionInProgress)
    }

    func testIntentionalTransitionFlagSetDuringStop() async {
        // Observe the gate inside stopKanata before the trailing grace begins.
        var seenDuringStop: Bool?
        coordinator.onStateChanged = { [unowned self] in
            if seenDuringStop == nil {
                seenDuringStop = coordinator.isIntentionalTransitionInProgress
            }
        }

        coordinator.testSessionStop = { self.coordinator.onStateChanged?(); return true }
        _ = await coordinator.stopKanata(reason: "test")

        XCTAssertEqual(seenDuringStop, true, "Transition gate must be closed during the stop")
    }

    func testIntentionalTransitionGraceHoldsBrieflyAfterStop() async {
        _ = await coordinator.stopKanata(reason: "test")
        XCTAssertTrue(
            coordinator.isIntentionalTransitionInProgress,
            "Gate should remain closed during the post-stop grace window"
        )
    }

    func testStartClearsLingeringStopGrace() async {
        // Transport failures from a new worker must remain visible.
        _ = await coordinator.stopKanata(reason: "stop for restart")
        XCTAssertTrue(coordinator.isIntentionalTransitionInProgress, "Grace armed after stop")

        _ = await coordinator.startKanata(reason: "restart")

        XCTAssertFalse(
            coordinator.isIntentionalTransitionInProgress,
            "Starting a new kanata must clear the stale stop-grace so post-start reload failures are caught"
        )
    }

    // MARK: - Restart

    func testRestartCallsSessionStopThenStart() async {
        var operations: [String] = []
        coordinator.testSessionStop = { operations.append("stop"); return true }
        coordinator.testSessionStart = { _ in operations.append("start"); return true }
        let restarted = await coordinator.restartKanata(reason: "test restart")
        XCTAssertTrue(restarted)
        XCTAssertEqual(operations, ["stop", "start"])
    }

    func testRestartRefusesStartAfterSessionStopFailure() async {
        var startCalls = 0
        coordinator.testSessionStop = { false }
        coordinator.testSessionStart = { _ in startCalls += 1; return true }
        let restarted = await coordinator.restartKanata(reason: "test restart")
        XCTAssertFalse(restarted)
        XCTAssertEqual(startCalls, 0)
    }

    // MARK: - Runtime Status

    func testRuntimeStatusReportsStartingDuringStart() async {
        coordinator.isStartingKanata = true

        let status = await coordinator.currentRuntimeStatus()

        XCTAssertEqual(status, .starting)
    }

    func testRuntimeStatusReportsStoppedWhenDaemonNotRunning() async {
        // In test env, daemon is not running
        let status = await coordinator.currentRuntimeStatus()

        // Should be stopped or unknown (not starting, not running)
        XCTAssertFalse(status.isRunning)
        XCTAssertNotEqual(status, .starting)
    }

    // MARK: - Startup Window

    func testTransientStartupWindowDuringStart() async {
        coordinator.isStartingKanata = true

        let inWindow = await coordinator.isInTransientRuntimeStartupWindow()

        XCTAssertTrue(inWindow, "Should be in startup window while start is in progress")
    }

    func testCompletedPermissionRefusalExposesStoppedStateUntilExplicitRetry() async {
        coordinator.testSessionConfigurationValidation = { .valid }
        var starts = 0
        coordinator.testSessionStart = { _ in
            starts += 1
            let transient = await self.coordinator.isInTransientRuntimeStartupWindow()
            let status = await self.coordinator.currentRuntimeStatus()
            XCTAssertTrue(transient, "An admitted start is transient while its result is pending")
            XCTAssertEqual(status, .starting)
            return false
        }
        defer { coordinator.testSessionStart = nil }

        let denied = await coordinator.startKanata(reason: "Automatic start before permission grant")
        XCTAssertFalse(denied)
        let status = await coordinator.currentRuntimeStatus()
        let transient = await coordinator.isInTransientRuntimeStartupWindow()
        XCTAssertEqual(status, .stopped)
        XCTAssertFalse(transient, "A completed refusal cannot hide the wizard's Start action")
        XCTAssertFalse(ServiceStatusEvaluator.shouldRetryTransientStatus(
            runtimeStatus: .stopped, isInTransientStartupWindow: transient, completedAttempts: 1
        ))
        XCTAssertFalse(ServiceStatusEvaluator.didExhaustTransientStatus(
            runtimeStatus: .stopped, isInTransientStartupWindow: transient, completedAttempts: 30
        ))
        XCTAssertEqual(starts, 1, "Permission grant alone does not request another start")

        // Model the newly granted permission without mutating a captured value.
        coordinator.testSessionStart = { _ in
            starts += 1
            let transient = await self.coordinator.isInTransientRuntimeStartupWindow()
            XCTAssertTrue(transient)
            return true
        }
        let retried = await coordinator.startKanata(reason: "Wizard explicit Start after permission grant")
        XCTAssertTrue(retried)
        XCTAssertEqual(starts, 2)
        let afterRetry = await coordinator.isInTransientRuntimeStartupWindow()
        XCTAssertFalse(afterRetry)
    }

    func testNotInStartupWindowWhenIdle() async {
        coordinator.isStartingKanata = false

        let inWindow = await coordinator.isInTransientRuntimeStartupWindow()

        XCTAssertFalse(inWindow, "A newly created idle session has no pending start")
    }
}
