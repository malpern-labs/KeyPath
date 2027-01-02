import AppKit
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathWizardCore
@preconcurrency import XCTest

/// No real NSRunningApplication, process signal, CGEvent or host launch is used here.
/// The existing DEBUG operations are inside the production admission boundary.
@MainActor
final class SessionLifecycleInterleavingTests: KeyPathTestCase {
    private var coordinator: ServiceLifecycleCoordinator!

    @MainActor
    private final class Pause {
        private let entry = XCTestExpectation(description: "Lifecycle seam entered")
        private var released = false
        private var releaseWaiter: CheckedContinuation<Void, Never>?

        func suspend() async {
            // A timed-out entry wait may release before the seam finally enters.
            guard !released else { return }
            await withCheckedContinuation { continuation in
                releaseWaiter = continuation
                entry.fulfill()
            }
        }

        func waitUntilEntered() async {
            let outcome = await XCTWaiter.fulfillment(of: [entry], timeout: 120)
            if outcome != .completed {
                release()
                XCTFail("Lifecycle seam did not enter within five seconds")
            }
        }

        func release() {
            released = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }
    }

    override func tearDown() async throws {
        coordinator?.testSessionStart = nil
        coordinator?.testSessionStop = nil
        try await super.tearDown()
    }

    override func setUp() async throws {
        try await super.setUp()
        coordinator = ServiceLifecycleCoordinator()
    }

    private func nextRequest(_ operation: @escaping @MainActor () async -> Bool) async -> Task<Bool, Never> {
        let observed = XCTestExpectation(description: "Lifecycle request observed")
        coordinator.testSessionRequestObserved = { [self] _ in
            coordinator.testSessionRequestObserved = nil
            observed.fulfill()
        }
        let task = Task { @MainActor in await operation() }
        let outcome = await XCTWaiter.fulfillment(of: [observed], timeout: 120)
        if outcome != .completed {
            coordinator.testSessionRequestObserved = nil
            task.cancel()
            XCTFail("Lifecycle request was not observed within five seconds")
        }
        return task
    }

    private func completion<Value: Sendable>(of task: Task<Value, Never>, fallback: Value) async -> Value {
        let completed = XCTestExpectation(description: "Lifecycle task completed")
        var result: Value?
        let observer = Task { @MainActor in
            result = await task.value
            completed.fulfill()
        }
        let outcome = await XCTWaiter.fulfillment(of: [completed], timeout: 120)
        guard outcome == .completed else {
            task.cancel()
            observer.cancel()
            XCTFail("Lifecycle task did not complete within five seconds")
            return fallback
        }
        return result ?? fallback
    }

    func testLifecycleOperationsUseTheirOwnCoordinatorFixtures() async {
        let other = ServiceLifecycleCoordinator()
        var events: [String] = []
        coordinator.testSessionStart = { reason in events.append("first start: \(reason)"); return false }
        other.testSessionStart = { reason in events.append("second start: \(reason)"); return false }
        coordinator.testSessionStop = { events.append("first stop"); return true }
        other.testSessionStop = { events.append("second stop"); return true }

        _ = await coordinator.startKanata(reason: "first")
        _ = await other.startKanata(reason: "second")
        _ = await coordinator.turnOff(reason: "Test")
        _ = await other.turnOff(reason: "Test")

        XCTAssertEqual(events, ["first start: first", "second start: second", "first stop", "second stop"])
    }

    /// Regression (mini, 2026-10-19): with the chosen keyboard unplugged and
    /// several others connected, automatic Caps setup cannot choose, and that
    /// used to refuse the whole start. The session now starts with Caps Lock
    /// rules paused; every other rule runs.
    func testFailedCapsPreparationStillStartsTheSession() async {
        struct NoKeyboard: Error {}
        var launches: [String] = []
        coordinator.testSessionStart = { reason in
            launches.append(reason)
            return true
        }
        defer { coordinator.testSessionStart = { _ in false } }
        coordinator.testSessionCapsPreparation = { throw NoKeyboard() }
        let started = await coordinator.startKanata()
        XCTAssertTrue(started)
        XCTAssertEqual(launches.count, 1)
    }

    func testCancelledCapsPreparationDoesNotPublishRefusal() async {
        let pause = Pause()
        coordinator.testSessionCapsPreparation = {
            await pause.suspend()
            throw CancellationError()
        }
        let restart = Task { await self.coordinator.restartKanata() }
        await pause.waitUntilEntered()
        let generation = coordinator.sessionIntentGeneration
        restart.cancel()
        pause.release()
        let restarted = await completion(of: restart, fallback: true)
        XCTAssertFalse(restarted)
        XCTAssertNotEqual(coordinator.sessionIntentGeneration, generation, "The cancelled restart is retired")
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testRepeatedHealthyStartTransfersSupervisionToLatestIntent() async {
        coordinator.testSessionStart = nil
        var adopted: [UInt64] = []
        coordinator.testSessionRunningReadiness = { true }
        coordinator.testSessionSupervisionStarted = { adopted.append($0) }
        let first = await coordinator.startKanata()
        let second = await coordinator.startKanata()
        XCTAssertTrue(first)
        XCTAssertTrue(second)
        XCTAssertEqual(adopted, [1, 2], "The real healthy-session fast path must re-adopt supervision")
        XCTAssertEqual(adopted.last, coordinator.sessionIntentGeneration)
    }

    /// The watch for an unplugged Caps keyboard ends with each new start, which can keep the same worker.
    func testStartingAgainKeepsWatchingForTheCapsKeyboard() async throws {
        let suite = "caps-watch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        coordinator.capsSelections = SessionCapsSelectionStore(defaults: defaults)
        coordinator.capsSelections.setDisplaced(Data("{}".utf8), name: "Keyboard")
        coordinator.testSessionStart = nil
        coordinator.testSessionRunningReadiness = { true }
        coordinator.testSessionSupervisionStarted = { _ in }
        for _ in 1 ... 2 {
            _ = await coordinator.startKanata()
            XCTAssertEqual(coordinator.sessionCapsReconnectTask?.isCancelled, false)
            coordinator.sessionCapsReconnectTask?.cancel()
        }
    }

    /// Without the check, a keyboard the rules no longer need restarted remapping every two seconds.
    func testAReturnedKeyboardRestartsOnlyAStartThatWouldUseIt() async {
        var reasons: [String] = []
        coordinator.testSessionStart = { reasons.append($0); return true }
        coordinator.testSessionStop = { true }
        _ = await coordinator.startKanata()
        coordinator.capsSetupPicksKeyboard = { false }
        let unneeded = await coordinator.restartOntoReturnedKeyboard(generation: coordinator.sessionIntentGeneration)
        XCTAssertFalse(unneeded, "keep watching")
        XCTAssertEqual(reasons, ["Manual start"])
        coordinator.capsSetupPicksKeyboard = { true }
        let needed = await coordinator.restartOntoReturnedKeyboard(generation: coordinator.sessionIntentGeneration)
        XCTAssertTrue(needed)
        XCTAssertEqual(reasons, ["Manual start", "Caps Lock keyboard reconnected (restart)"])
    }

    /// Setup opened, and Settings said "Service Stopped", while a restart was still stopping the old worker.
    func testEveryStepOfARestartIsOnItsWay() async {
        var steps: [String] = []
        func note(_ step: String) async {
            steps.append(step)
            XCTAssertTrue(coordinator.isBringingRemappingOn, step)
            let opensNoSetup = await coordinator.isOnOrComingBack()
            XCTAssertTrue(opensNoSetup, step)
        }
        coordinator.testSessionCapsPreparation = { await note("prepare") }
        coordinator.capsSetupPicksKeyboard = { true }
        coordinator.testSessionStop = { [self] in
            await note("stop")
            let status = await coordinator.currentRuntimeStatus()
            XCTAssertEqual(status, .starting)
            return true
        }
        let before = Date()
        coordinator.testSessionStart = { _ in await note("launch"); return true }
        _ = await coordinator.restartKanata()
        XCTAssertEqual(steps, ["prepare", "stop", "launch"])
        XCTAssertFalse(coordinator.isBringingRemappingOn)
        XCTAssertFalse(coordinator.cameOn(after: before), "a worker that says nothing is not on")
        coordinator.testSessionCurrentReport = { Self.report(.running, tapActive: true) }
        XCTAssertTrue(coordinator.cameOn(after: before), "the check is behind")
        XCTAssertFalse(coordinator.cameOn(after: .distantFuture), "a later check that finds a fault is right")
        coordinator.testSessionCurrentReport = nil

        coordinator.testSessionStop = { [self] in
            XCTAssertFalse(coordinator.isBringingRemappingOn, "a stop is not a restart")
            return true
        }
        _ = await coordinator.turnOff(reason: "person")
    }

    /// After two crashes in a minute KeyPath waits before it tries again. Status said "Starting…" all that time,
    /// though the rules had been refused meanwhile.
    func testARefusalMeanwhileIsNotOnItsWay() async {
        coordinator.testSessionStart = { _ in true }
        coordinator.testSessionStop = { true }
        _ = await coordinator.startKanata()
        await coordinator.whileBringingOn(coordinator.sessionIntentGeneration) {
            XCTAssertTrue(coordinator.isBringingRemappingOn)
            coordinator.testSessionConfigurationValidation = { .invalid(reason: "fixture") }
            XCTAssertNotNil(coordinator.configurationRefusalForStartup())
            XCTAssertFalse(coordinator.isBringingRemappingOn, "Status says why instead")
            coordinator.testSessionConfigurationValidation = { .valid }
            XCTAssertNil(coordinator.configurationRefusalForStartup())
            XCTAssertTrue(coordinator.isBringingRemappingOn)
            coordinator.sessionRecoveryRefusal = "fixture"
            XCTAssertFalse(coordinator.isBringingRemappingOn)
        }
    }

    /// Stop says so at once, though the step that it interrupts has yet to return.
    func testStopEndsARestartThatIsStillStoppingTheOldWorker() async {
        let stopping = Pause()
        coordinator.testSessionStart = { _ in true }
        coordinator.testSessionStop = { await stopping.suspend(); return true }
        let restart = Task { @MainActor in await coordinator.restartKanata() }
        await stopping.waitUntilEntered()
        XCTAssertTrue(coordinator.isBringingRemappingOn)
        let off = await nextRequest { [self] in await coordinator.turnOff(reason: "person") }
        XCTAssertFalse(coordinator.isBringingRemappingOn)
        let status = await coordinator.currentRuntimeStatus()
        XCTAssertEqual(status, .stopped)
        stopping.release()
        _ = await completion(of: restart, fallback: false)
        _ = await completion(of: off, fallback: false)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    private static func report(_ state: SessionRuntimeReport.State, tapActive: Bool = false) -> SessionRuntimeReport {
        .init(nonce: "n", pid: 1, uid: 501, state: state, accessibility: true, effectiveInputAccess: true,
              tapActive: tapActive, inputCount: 0, outputCount: 0, timestamp: Date())
    }

    /// The engine died without a word: remapping comes back, and setup stays closed while it does.
    func testACrashedWorkerIsReplaced() async {
        var starts: [String] = []
        var errors: [String] = []
        var onItsWay: [Bool] = []
        coordinator.testSessionStart = { starts.append($0); return true }
        coordinator.testSessionStop = { true }
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionCapabilityProbe = { nil }
        coordinator.testSessionCapsRecovery = { [self] in onItsWay.append(coordinator.isBringingRemappingOn) }
        coordinator.onError = { if let message = $0 { errors.append(message) } }
        for access in [Bool?.none, false] {
            _ = await coordinator.startKanata(reason: "person")
            coordinator.tapRecoveryBudget = TapRecoveryBudget()
            coordinator.testSessionCapabilityProbe = {
                access.map { .init(runtimeAccessibility: $0, keyAccess: $0, source: "fixture", timestamp: Date()) }
            }
            let app = EndedWorker()
            let nonce = UUID().uuidString
            coordinator.sessionApplication = app
            coordinator.sessionNonce = nonce
            // Opening KeyPath before the supervisor's next look opened setup.
            coordinator.sessionSupervisionTask = Task {}
            XCTAssertTrue(coordinator.isBringingRemappingOn, "it has only just ended")
            let keepsLooking = await coordinator.superviseSessionTick(
                expectedNonce: nonce, pid: app.processIdentifier, generation: coordinator.sessionIntentGeneration
            )
            XCTAssertFalse(keepsLooking)
            XCTAssertFalse(coordinator.isBringingRemappingOn, "it is over")
        }
        XCTAssertEqual(starts, ["person", "worker-crashed", "person"], "without access it can't come back")
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(onItsWay, [true, true])
    }

    func testOnlyAWorkerThatSaidNothingCrashed() {
        XCTAssertTrue(ServiceLifecycleCoordinator.diedWithoutAReason(nil))
        for state in [SessionRuntimeReport.State.running, .starting] {
            XCTAssertTrue(ServiceLifecycleCoordinator.diedWithoutAReason(Self.report(state)))
        }
        for state in [SessionRuntimeReport.State.stopped, .failed, .secureInput] {
            XCTAssertFalse(ServiceLifecycleCoordinator.diedWithoutAReason(Self.report(state)), "\(state) says why")
        }
    }

    /// Stop and Quit wait for a start, so a launch that macOS never answers must end.
    func testALaunchThatIsNotAnsweredEndsAndALateWorkerIsStopped() async {
        let launch = Pause()
        let stopped = XCTestExpectation(description: "the late worker is stopped")
        var late: [Int] = []
        do {
            _ = try await ServiceLifecycleCoordinator.answer(within: .seconds(30), of: {
                await launch.suspend()
                return 7
            }, tooLate: { late.append($0); stopped.fulfill() }, sleep: { limit in
                XCTAssertEqual(limit, .seconds(30))
                await launch.waitUntilEntered()
            })
            XCTFail("it was never answered")
        } catch { XCTAssertTrue(error is ServiceLifecycleCoordinator.NoAnswer) }
        XCTAssertEqual(late, [])
        launch.release()
        await fulfillment(of: [stopped], timeout: 60)
        XCTAssertEqual(late, [7])

        let inTime = try? await ServiceLifecycleCoordinator.answer(within: .seconds(30), of: { 8 }, tooLate: { late.append($0) })
        XCTAssertEqual(inTime, 8)
        XCTAssertEqual(late, [7])
    }

    /// The first change to end turned remapping back on, and that start took the place of the second change.
    func testTwoChangesToCapsLockAreBothMadeInOrder() async {
        let coordinator = coordinator!
        var commits: [Int] = []
        var starts = 0
        coordinator.testSessionStop = { true }
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        // As in the app, where saving takes turns too.
        let saving = ConfigurationOperationGate()
        let first = Pause(), second = Pause()
        func change(_ number: Int) async -> Bool {
            await coordinator.whileChangingCaps {
                let made = await (try? saving.withOperation { @MainActor _ in
                    await coordinator.changeCapsSelection(verify: { await (number == 1 ? first : second).suspend() },
                                                          commit: { commits.append(number) })
                }) ?? false
                // The second is under way before the first hears that it is done.
                if number == 1 { await second.waitUntilEntered() }
                return made
            }
        }
        let one = Task { @MainActor in await change(1) }
        await first.waitUntilEntered()
        let asked = XCTestExpectation(description: "the second change was asked for")
        let two = Task { @MainActor in asked.fulfill(); return await change(2) }
        await fulfillment(of: [asked], timeout: 60)
        first.release()
        // A start asked for now is the fault, and would wait for the second change: let it show.
        coordinator.testSessionRequestObserved = { _ in second.release() }
        _ = await completion(of: one, fallback: false)
        coordinator.testSessionRequestObserved = nil
        second.release()
        let made = await [completion(of: one, fallback: false), completion(of: two, fallback: false)]
        XCTAssertEqual(made, [true, true])
        XCTAssertEqual(commits, [1, 2])
        XCTAssertEqual(starts, 2, "remapping comes back once, after both")
        XCTAssertTrue(coordinator.sessionWantsRunning)
    }

    func testAnOldSignOfRecoveryDoesNotKeepSetupClosed() async {
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        coordinator.sessionLateSince = .now
        let late = await coordinator.isOnOrComingBack()
        XCTAssertTrue(late)
        coordinator.sessionLateSince = .now - .seconds(60)
        coordinator.bringingOn = coordinator.sessionIntentGeneration - 1
        let old = await coordinator.isOnOrComingBack()
        XCTAssertFalse(old, "a worker that is gone, or a start that was replaced")
    }

    func testHealthyWorkerPendingCleanupCannotBeAdopted() async {
        coordinator.testSessionStart = nil
        coordinator.testSessionRunningReadiness = { true }
        var adopted = false
        coordinator.testSessionSupervisionStarted = { _ in adopted = true }
        coordinator.sessionCleanupTask = Task {}
        defer { coordinator.sessionCleanupTask = nil }
        let started = await coordinator.startKanata()
        XCTAssertFalse(started)
        XCTAssertFalse(adopted)
    }

    func testRepeatedCapsRecoveryRefusalIsReportedOnce() async {
        var errors = 0
        coordinator.onError = { _ in errors += 1 }
        coordinator.testSessionCapsRecovery = { throw CancellationError() }
        let first = await coordinator.restoreSessionCaps(for: nil)
        let second = await coordinator.restoreSessionCaps(for: nil)
        XCTAssertFalse(first)
        XCTAssertFalse(second)
        XCTAssertEqual(errors, 1)
    }

    func testHealthyReportWithFailedTCPStopsInsteadOfAbandoningOutputs() async {
        coordinator.testSessionStart = nil
        var held = true
        var adoptionCount = 0
        coordinator.testSessionRunningReadiness = { false }
        coordinator.testSessionSupervisionStarted = { _ in adoptionCount += 1 }
        coordinator.testSessionStop = { held = false; return true }
        var errors: [String] = []
        coordinator.onError = { if let message = $0 { errors.append(message) } }
        let result = await coordinator.startKanata()
        XCTAssertFalse(result, "tests cannot launch a worker")
        XCTAssertFalse(held)
        XCTAssertEqual(adoptionCount, 0)
        XCTAssertTrue(errors.last?.contains("disabled in unit tests") == true, "asking for remapping launches a new worker")
    }

    /// An update, Quit or Uninstall that stops partway left remapping off without a word.
    func testEndingAPauseTurnsRemappingBackOnIfItIsWanted() async {
        let cases: [(before: String, during: String, comesBack: Bool)] = [
            ("on", "nothing", true), ("off", "nothing", false), ("on", "turn off", false), ("off", "turn on", true),
            ("on", "another pause", true), ("practice", "nothing", true), ("caps change", "nothing", true),
        ]
        for pause in [ServiceLifecycleCoordinator.Pause.update, .termination, .uninstall] {
            for (before, during, comesBack) in cases {
                let coordinator = ServiceLifecycleCoordinator()
                let resumed = XCTestExpectation(description: "remapping is back on")
                var starts: [String] = []
                coordinator.testSessionStop = { true }
                coordinator.testSessionStart = { _ in true }
                if before != "off" { _ = await coordinator.startKanata() }
                if before == "practice" { _ = await coordinator.pauseForPractice() }
                if before == "caps change" { _ = await coordinator.changeCapsSelection(verify: {}, commit: {}) }
                coordinator.testSessionStart = { starts.append($0); resumed.fulfill(); return true }
                _ = await coordinator.stop(for: pause)
                switch during {
                case "turn off": _ = await coordinator.turnOff(reason: "person")
                case "turn on": _ = await coordinator.startKanata()
                case "another pause":
                    let other: ServiceLifecycleCoordinator.Pause = pause == .update ? .termination : .update
                    coordinator.setPause(other, active: true)
                    coordinator.setPause(other, active: false)
                default: break
                }
                // Whoever paused before this does not turn it back on underneath it.
                await coordinator.testResumeAfterCapsSelectionChange()
                await Task { @MainActor in }.value
                XCTAssertEqual(starts, [], "\(pause), \(before), \(during): still paused")
                coordinator.setPause(pause, active: false)
                if comesBack {
                    await fulfillment(of: [resumed], timeout: 60)
                } else {
                    XCTAssertFalse(coordinator.sessionWantsRunning, "\(pause), \(before), \(during)")
                }
                XCTAssertEqual(starts, comesBack ? ["No longer paused"] : [], "\(pause), \(before), \(during)")
            }
        }
    }

    private final class EndedWorker: NSRunningApplication, @unchecked Sendable {
        override var isTerminated: Bool {
            true
        }

        /// Nothing is ever sent a signal by this number.
        override var processIdentifier: pid_t {
            -1
        }
    }

    private final class RunningWorker: NSRunningApplication, @unchecked Sendable {
        override var isTerminated: Bool {
            false
        }

        override var processIdentifier: pid_t {
            -1
        }
    }

    func testTheSupervisorNoticesALateReport() async {
        _ = await coordinator.startKanata()
        let app = RunningWorker()
        coordinator.sessionApplication = app
        coordinator.sessionNonce = UUID().uuidString
        defer {
            coordinator.sessionApplication = nil
            coordinator.sessionNonce = nil
        }
        coordinator.testSessionCurrentReport = { nil }
        let keepsLooking = await coordinator.superviseSessionTick(
            expectedNonce: coordinator.sessionNonce!, pid: app.processIdentifier, generation: coordinator.sessionIntentGeneration
        )
        XCTAssertTrue(keepsLooking, "one late report is not the end")
        XCTAssertNotNil(coordinator.sessionLateSince, "but it counts from here")
    }

    /// A second edit cancels the restart that the first one asked for, which turned remapping off.
    func testACancelledRestartLeavesRemappingAsItWas() async {
        for wasOn in [true, false] {
            let coordinator = ServiceLifecycleCoordinator()
            coordinator.testSessionStop = { true }
            coordinator.testSessionStart = { _ in true }
            if wasOn { _ = await coordinator.startKanata() }
            let pause = Pause()
            let back = XCTestExpectation(description: "remapping is back on")
            var starts: [String] = []
            coordinator.testSessionStart = {
                starts.append($0)
                if starts.count == 1 { await pause.suspend() } else { back.fulfill() }
                return true
            }
            let restart = Task { await coordinator.restartKanata(reason: "edit") }
            await pause.waitUntilEntered()
            restart.cancel()
            pause.release()
            let restarted = await restart.value
            XCTAssertFalse(restarted)
            if wasOn { await fulfillment(of: [back], timeout: 60) }
            XCTAssertEqual(starts, wasOn ? ["edit (restart)", "A restart was cancelled"] : ["edit (restart)"])
            XCTAssertEqual(coordinator.sessionWantsRunning, wasOn)
        }
    }

    func testACancelledStartKeepsTurnedOffTurnedOff() async {
        _ = await coordinator.turnOff(reason: "person")
        let pause = Pause()
        coordinator.testSessionStart = { _ in await pause.suspend(); return true }
        let start = Task { await coordinator.startKanata() }
        await pause.waitUntilEntered()
        start.cancel()
        pause.release()
        _ = await start.value
        XCTAssertTrue(coordinator.isTurnedOff)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    /// The end of a pause looked, and then started, with a gap in which the person could turn it off.
    func testTurningOffAsAPauseEndsWins() async {
        for round in 0 ..< 400 {
            let coordinator = ServiceLifecycleCoordinator()
            coordinator.testSessionStart = { _ in true }
            coordinator.testSessionStop = { true }
            _ = await coordinator.startKanata()
            coordinator.setPause(.update, active: true)
            coordinator.setPause(.update, active: false)
            for _ in 0 ..< round % 8 {
                await Task.yield()
            }
            _ = await coordinator.turnOff(reason: "person")
            for _ in 0 ..< 8 {
                await Task.detached { @MainActor in }.value
            }
            XCTAssertTrue(coordinator.isTurnedOff, "round \(round)")
            if !coordinator.isTurnedOff { return }
        }
    }

    /// Practice could not turn it on itself, or a Caps Lock change came in between.
    func testRemappingComesBackAfterPracticeWhoeverEndsIt() async {
        for capsChange in [false, true] {
            let coordinator = ServiceLifecycleCoordinator()
            var starts = 0
            coordinator.testSessionStop = { true }
            coordinator.testSessionWakeReady = { true }
            coordinator.testSessionCapabilityProbe = { nil }
            coordinator.testSessionStart = { _ in starts += 1; return true }
            _ = await coordinator.startKanata()
            _ = await coordinator.pauseForPractice()
            XCTAssertFalse(coordinator.sessionWantsRunning)
            if capsChange {
                _ = await coordinator.changeCapsSelection(verify: {}, commit: {})
                await coordinator.testResumeAfterCapsSelectionChange()
            } else {
                HomeRowPause.live(coordinator).giveUp()
                await coordinator.sessionSupervisionTask?.value
            }
            XCTAssertEqual(starts, 2)
            XCTAssertTrue(coordinator.sessionWantsRunning)
        }
    }

    func testStartingAgainSaysAgainWhyItCannot() async {
        var errors = 0
        coordinator.onError = { if $0 != nil { errors += 1 } }
        coordinator.testSessionCapsRecovery = { throw SessionCapsHIDUtilTransport.Refusal.commandFailed }
        coordinator.testSessionStart = { [self] _ in await coordinator.restoreSessionCaps(for: nil) }
        _ = await coordinator.startKanata()
        _ = await coordinator.startKanata()
        XCTAssertEqual(errors, 2)
    }

    func testRemappingComesBackOnceALateCleanupIsDone() async {
        for (wanted, practicing, lossHandled) in [
            (true, false, false), (false, false, false), (true, true, false), (true, false, true),
        ] {
            let coordinator = ServiceLifecycleCoordinator()
            var starts: [String] = []
            coordinator.testSessionStop = { true }
            coordinator.testSessionWakeReady = { true }
            coordinator.testSessionCapabilityProbe = { nil }
            coordinator.testSessionStart = { starts.append($0); return true }
            _ = await coordinator.startKanata()
            if !wanted { _ = await coordinator.turnOff(reason: "person") }
            if practicing { _ = await coordinator.pauseForPractice() }
            let app = EndedWorker()
            let nonce = UUID().uuidString
            coordinator.sessionApplication = app
            coordinator.sessionNonce = nonce
            if lossHandled {
                // A start that gave up had already dealt with this worker's loss.
                coordinator.tapRecoveryBudget.recordAttempt(now: .now - .seconds(120), nonce: nonce)
            }
            var waits: [Duration] = []
            var failures = 7
            coordinator.testSessionCleanupWait = {
                // It may never succeed, so it is "on its way" only for the first few tries.
                XCTAssertEqual(coordinator.sessionCleanupIsLate, waits.count >= 3)
                waits.append($0)
            }
            coordinator.testSessionCapsRecovery = {
                failures -= 1
                if failures >= 0 { throw SessionCapsHIDUtilTransport.Refusal.commandFailed }
            }
            // The worker ended by itself, or outlived its stop, and its Caps Lock mapping is still there.
            if practicing {
                let stopped = await coordinator.stopSessionRuntime()
                XCTAssertFalse(stopped)
            } else if wanted {
                let keepsLooking = await coordinator.superviseSessionTick(
                    expectedNonce: nonce, pid: app.processIdentifier, generation: coordinator.sessionIntentGeneration
                )
                XCTAssertFalse(keepsLooking)
            } else {
                let stopped = await coordinator.stopSessionRuntime()
                XCTAssertFalse(stopped)
            }
            XCTAssertEqual(starts.count, 1, "nothing starts before the cleanup is done")
            await coordinator.sessionCleanupTask?.value
            XCTAssertEqual(waits, [2, 4, 8, 16, 32, 60, 60].map { .seconds($0) })
            XCTAssertNil(coordinator.sessionNonce)
            await coordinator.sessionSupervisionTask?.value
            XCTAssertEqual(starts.count, wanted ? 2 : 1)
        }
    }

    func testASlowCapsRestoreIsTriedAgainAndARefusalIsNot() async {
        let cases: [(error: SessionCapsHIDUtilTransport.Refusal, failures: Int, tries: Int, restores: Bool)] = [
            (.timedOut, 1, 2, true), (.timedOut, 9, 3, false), (.commandFailed, 1, 1, false),
        ]
        for (error, failures, tries, restores) in cases {
            var count = 0
            coordinator.testSessionCapsRecovery = {
                count += 1
                if count <= failures { throw error }
            }
            let restored = await coordinator.restoreSessionCaps(for: nil)
            XCTAssertEqual(count, tries)
            XCTAssertEqual(restored, restores)
        }
    }

    func testStartingRemappingSaysSo() async {
        coordinator.testSessionStart = nil
        coordinator.testSessionRunningReadiness = { true }
        coordinator.testSessionSupervisionStarted = { _ in }
        var times = 0
        coordinator.onRemappingStarted = { times += 1 }
        _ = await coordinator.startKanata()
        XCTAssertEqual(times, 1, "the emergency stop is armed from here")
    }

    func testOverlappingStartsCleanLateOldLaunchBeforeNewLaunch() async {
        let pause = Pause()
        var events: [String] = []
        var live: String?
        coordinator.testSessionStart = { reason in
            events.append("start:\(reason)")
            if reason == "old" { await pause.suspend() }
            XCTAssertNil(live, "A previous launch must be cleaned before a new one")
            live = reason
            return true
        }
        coordinator.testSessionStop = { events.append("cleanup:\(live ?? "none")"); live = nil; return true }
        let old = Task { await coordinator.startKanata(reason: "old") }
        await pause.waitUntilEntered()
        let new = await nextRequest { await self.coordinator.startKanata(reason: "new") }
        XCTAssertEqual(events, ["start:old"])
        XCTAssertTrue(coordinator.isStartingKanata)
        pause.release()
        let oldResult = await completion(of: old, fallback: false)
        let newResult = await completion(of: new, fallback: false)
        XCTAssertFalse(oldResult, "Superseded startup cannot report success")
        XCTAssertTrue(newResult)
        XCTAssertEqual(events, ["start:old", "cleanup:old", "start:new"])
        XCTAssertEqual(live, "new")
        XCTAssertFalse(coordinator.isStartingKanata)
        _ = await coordinator.turnOff(reason: "Test")
    }

    func testStopDuringLateStartCleansBeforeReturningAndPreventsSuccess() async {
        let pause = Pause()
        var held = false
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; await pause.suspend(); held = true; return true }
        coordinator.testSessionStop = { held = false; return true }
        let start = Task { await coordinator.startKanata() }
        await pause.waitUntilEntered()
        let stop = await nextRequest { await self.coordinator.turnOff(reason: "Test") }
        XCTAssertFalse(coordinator.sessionWantsRunning)
        pause.release()
        let startResult = await completion(of: start, fallback: false)
        let stopResult = await completion(of: stop, fallback: false)
        XCTAssertFalse(startResult)
        XCTAssertTrue(stopResult)
        XCTAssertFalse(held)
        XCTAssertEqual(starts, 1)
    }

    /// A keyboard that cannot be chosen automatically no longer vetoes the
    /// restart (which used to leave a just-saved profile unapplied): the
    /// session restarts with Caps Lock rules paused, and nothing is an error.
    func testCapsSelectionRefusalRestartsWithCapsPaused() async {
        var starts = 0
        var stops = 0
        var errors: [String] = []
        coordinator.testSessionStart = { _ in
            starts += 1
            return true
        }
        coordinator.testSessionStop = { stops += 1; return true }
        let started = await coordinator.startKanata()
        XCTAssertTrue(started)
        coordinator.onError = { if let error = $0 { errors.append(error) } }
        coordinator.testSessionCapsPreparation = {
            throw NSError(domain: "CapsSelectionTest", code: 1)
        }

        let restarted = await coordinator.restartKanata(reason: "Caps mode changed")

        XCTAssertTrue(restarted)
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(errors, [])
    }

    func testCapsPreparationRunsOnceBeforeRestartStopAndLaunch() async {
        var events: [String] = []
        coordinator.testSessionCapsPreparation = { events.append("prepare") }
        coordinator.testSessionStop = { events.append("stop"); return true }
        coordinator.testSessionStart = { _ in events.append("start"); return true }

        let restarted = await coordinator.restartKanata()

        XCTAssertTrue(restarted)
        XCTAssertEqual(events, ["prepare", "stop", "start"],
                       "A restart must not repeat selection persistence after stopping")
    }

    func testStopSupersedesSuspendedCapsPreparationWithoutRestartLaunch() async {
        let pause = Pause()
        var events: [String] = []
        coordinator.testSessionCapsPreparation = {
            events.append("prepare")
            await pause.suspend()
        }
        coordinator.testSessionStop = { events.append("stop"); return true }
        coordinator.testSessionStart = { _ in events.append("start"); return true }
        let restart = Task { await coordinator.restartKanata() }
        await pause.waitUntilEntered()
        let stop = await nextRequest { await self.coordinator.turnOff(reason: "Test") }
        XCTAssertEqual(events, ["prepare"], "Preflight must precede destructive restart work")
        pause.release()

        let restarted = await completion(of: restart, fallback: false)
        let stopped = await completion(of: stop, fallback: false)

        XCTAssertFalse(restarted)
        XCTAssertTrue(stopped)
        XCTAssertEqual(events, ["prepare", "stop"], "Only the newer explicit stop may stop the runtime")
    }

    func testRestartHoldsAdmissionAcrossStopAndSkipsStartAfterNewStop() async {
        let pause = Pause()
        var events: [String] = []
        coordinator.testSessionStop = {
            events.append("stop")
            if events.count == 1 { await pause.suspend() }
            return true
        }
        coordinator.testSessionStart = { _ in events.append("start"); return true }
        let restart = Task { await coordinator.restartKanata() }
        await pause.waitUntilEntered()
        let stop = await nextRequest { await self.coordinator.turnOff(reason: "Test") }
        XCTAssertEqual(events, ["stop"], "New stop cannot enter the active restart")
        pause.release()
        let restartResult = await completion(of: restart, fallback: false)
        let stopResult = await completion(of: stop, fallback: false)
        XCTAssertFalse(restartResult)
        XCTAssertTrue(stopResult)
        XCTAssertEqual(events, ["stop", "stop"])
    }

    func testCancelledQueuedStartNeverLaunchesAndDoesNotStrandPriorOutputs() async {
        let pause = Pause()
        var held = true
        var starts = 0
        coordinator.testSessionStop = {
            if held { await pause.suspend() }
            held = false
            return true
        }
        coordinator.testSessionStart = { _ in starts += 1; return true }
        let firstStop = Task { await coordinator.turnOff(reason: "Test") }
        await pause.waitUntilEntered()
        let queued = await nextRequest { await self.coordinator.startKanata() }
        queued.cancel()
        pause.release()
        _ = await completion(of: firstStop, fallback: false)
        let result = await completion(of: queued, fallback: false)
        XCTAssertFalse(result)
        XCTAssertEqual(starts, 0)
        XCTAssertFalse(held)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testCancelledAcceptedStopStillReleasesPriorHeldOutputs() async {
        let pause = Pause()
        var held = true
        var stopCalls = 0
        coordinator.testSessionStop = {
            stopCalls += 1
            if stopCalls == 1 { await pause.suspend() }
            held = false
            return true
        }
        coordinator.testSessionStart = { _ in XCTFail("Restart superseded by stop must not launch"); return false }
        let restart = Task { await coordinator.restartKanata() }
        await pause.waitUntilEntered()
        let stop = await nextRequest { await self.coordinator.turnOff(reason: "Test") }
        stop.cancel()
        pause.release()
        _ = await completion(of: restart, fallback: false)
        let stopped = await completion(of: stop, fallback: false)
        XCTAssertTrue(stopped, "Accepted stop cleanup survives caller cancellation")
        XCTAssertFalse(held)
        XCTAssertEqual(stopCalls, 2)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testCancellationAfterLaunchCompletionCleansOwnedOutput() async {
        let pause = Pause()
        var held = false
        coordinator.testSessionStart = { _ in await pause.suspend(); held = true; return true }
        coordinator.testSessionStop = { held = false; return true }
        let start = Task { await coordinator.startKanata() }
        await pause.waitUntilEntered()
        start.cancel()
        pause.release()
        let result = await completion(of: start, fallback: false)
        XCTAssertFalse(result)
        XCTAssertFalse(held)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testSecureResumeQueuedBeforeManualStopCannotRecreateWorker() async {
        let pause = Pause()
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        let initiallyStarted = await coordinator.startKanata()
        XCTAssertTrue(initiallyStarted)
        let oldGeneration = coordinator.sessionIntentGeneration
        // Hold the real gate, without inheriting its TaskLocal ownership in the
        // independent recovery task. Secure recovery uses the same boundary.
        let blocker = Task {
            try? await coordinator.sessionOperationGate.withOperation { _ in
                await pause.suspend()
            }
        }
        await pause.waitUntilEntered()
        let resume = await nextRequest { await self.coordinator.resumeSessionRuntime(expectedGeneration: oldGeneration) }
        let stop = await nextRequest { await self.coordinator.turnOff(reason: "Test") }
        pause.release()
        _ = await completion(of: blocker, fallback: ())
        let resumed = await completion(of: resume, fallback: false)
        let stopped = await completion(of: stop, fallback: false)
        XCTAssertFalse(resumed)
        XCTAssertTrue(stopped)
        XCTAssertEqual(starts, 1)
        XCTAssertFalse(coordinator.sessionWantsRunning)
    }

    func testCaptureRetryLimitUsesRollingWindow() {
        var budget = TapRecoveryBudget()
        let start = ContinuousClock.now
        for offset in [0, 60, 120] {
            let time = start + .seconds(offset)
            XCTAssertEqual(budget.decision(now: time, access: .granted), .retry)
            budget.recordAttempt(now: time, nonce: UUID().uuidString)
        }
        XCTAssertEqual(budget.decision(now: start + .seconds(599), access: .granted), .exhausted)
        XCTAssertEqual(budget.decision(now: start + .seconds(600), access: .granted), .retry)
        budget.recordAttempt(now: start + .seconds(600), nonce: UUID().uuidString)
        XCTAssertEqual(budget.decision(now: start + .seconds(601), access: .granted), .exhausted)
        XCTAssertEqual(budget.decision(now: start + .seconds(660), access: .granted), .retry)
    }

    func testDelayedCaptureRetry() async {
        await exerciseCooldown(stop: false, revoke: false)
    }

    func testStopCancelsCaptureRetry() async {
        await exerciseCooldown(stop: true, revoke: false)
    }

    func testAccessRecheckedAfterCooldown() async {
        await exerciseCooldown(stop: false, revoke: true)
    }

    private func exerciseCooldown(stop: Bool, revoke: Bool) async {
        let cause = "output-queue-overrun"
        let report = SessionRuntimeReport(
            nonce: UUID().uuidString, pid: 100, uid: 501, state: .failed,
            accessibility: true, effectiveInputAccess: true, tapActive: false,
            inputCount: 2, outputCount: 2, timestamp: Date(timeIntervalSince1970: 10), failure: cause
        )
        var starts = 0
        var probes = 0
        var granted = true
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.testSessionStop = { true }
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionCapabilityProbe = {
            probes += 1
            return .init(runtimeAccessibility: granted, keyAccess: granted, source: "fixture", timestamp: report.timestamp)
        }
        _ = await coordinator.startKanata()
        let start = ContinuousClock.now
        var clock = start + .seconds(10)
        coordinator.tapRecoveryBudget.recordAttempt(now: start, nonce: UUID().uuidString)
        let handled = await coordinator.handleCaptureLoss(
            report: report, cause: cause, generation: coordinator.sessionIntentGeneration,
            now: { clock }, waitUntil: { deadline in
                XCTAssertEqual(deadline, start + .seconds(60))
                XCTAssertEqual(starts, 1)
                clock = deadline
                granted = !revoke
                let waiting = await self.coordinator.isOnOrComingBack()
                XCTAssertTrue(waiting, "opening KeyPath now must not open setup")
                if stop {
                    _ = await self.coordinator.turnOff(reason: "Test")
                    let stopped = await self.coordinator.isOnOrComingBack()
                    XCTAssertFalse(stopped)
                }
            }
        )
        XCTAssertTrue(handled)
        XCTAssertNil(coordinator.bringingOn)
        XCTAssertEqual(starts, stop || revoke ? 1 : 2)
        XCTAssertEqual(probes, stop ? 1 : 2)
    }

    /// On January 1, 2027 one late report left remapping off for over three hours.
    func testALateWorkerIsGivenTimeThenRestarted() async {
        let (starts, errors) = await exerciseLateWorker()
        XCTAssertEqual(starts, ["Manual start", "heartbeat-lost"])
        XCTAssertEqual(errors, [])
    }

    func testStopEndsTheWaitToRestartALateWorker() async {
        let (starts, errors) = await exerciseLateWorker(justRestarted: true, stopWhileWaiting: true)
        XCTAssertEqual(starts, ["Manual start"])
        XCTAssertEqual(errors, [])
    }

    func testALateWorkerThatCannotRestartSaysSo() async {
        let (starts, errors) = await exerciseLateWorker(restarts: false)
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(errors, ["why it did not start"], "the reason is not covered up by another message")
    }

    func testALateWorkerWithoutAccessSaysSoAndStaysOff() async {
        let (starts, errors) = await exerciseLateWorker(access: false)
        XCTAssertEqual(starts, ["Manual start"])
        XCTAssertTrue(errors.last?.contains("System Settings") == true)
    }

    func testALateWorkerRestartsWhenTheMacIsTooBusyToReportAccess() async {
        let (starts, _) = await exerciseLateWorker(access: nil)
        XCTAssertEqual(starts.count, 2)
    }

    private func exerciseLateWorker(
        access: Bool? = true, restarts: Bool = true, justRestarted: Bool = false, stopWhileWaiting: Bool = false
    ) async -> (starts: [String], errors: [String]) {
        var starts: [String] = []
        var errors: [String] = []
        coordinator.testSessionStart = { starts.append($0); return true }
        coordinator.testSessionStop = { true }
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionCapsRecovery = {}
        coordinator.testSessionCapabilityProbe = {
            access.map { .init(runtimeAccessibility: $0, keyAccess: $0, source: "fixture", timestamp: Date()) }
        }
        _ = await coordinator.startKanata()
        coordinator.testSessionStart = { [self] in
            starts.append($0)
            XCTAssertFalse(Task.isCancelled, "stopping the old worker must not cancel the restart")
            if !restarts { coordinator.onError?("why it did not start") }
            return restarts
        }
        coordinator.onError = { if let message = $0 { errors.append(message) } }
        let nonce = UUID().uuidString
        coordinator.sessionNonce = nonce
        let generation = coordinator.sessionIntentGeneration
        let start = ContinuousClock.now
        var clock = start
        if justRestarted { coordinator.tapRecoveryBudget.recordAttempt(now: start, nonce: UUID().uuidString) }
        for seconds in [0, 1, 3] {
            clock = start + .seconds(seconds)
            let keepsLooking = await coordinator.handleLateSession(nonce: nonce, generation: generation, now: { clock })
            XCTAssertTrue(keepsLooking)
            XCTAssertEqual(coordinator.sessionNonce, nonce, "a worker that is only a little late keeps running")
        }
        clock = start + .seconds(5)
        // As in the app, where the supervisor does this on its own task and stopping cancels it.
        let supervisor = Task { @MainActor [self] in
            await coordinator.handleLateSession(nonce: nonce, generation: generation, now: { clock }, waitUntil: { deadline in
                clock = deadline
                if stopWhileWaiting { _ = await self.coordinator.turnOff(reason: "Test") }
            })
        }
        coordinator.sessionSupervisionTask = Task { await withTaskCancellationHandler { _ = await supervisor.value } onCancel: { supervisor.cancel() } }
        let keepsLooking = await supervisor.value
        XCTAssertFalse(keepsLooking)
        XCTAssertNil(coordinator.sessionNonce)
        return (starts, errors)
    }

    func testCaptureLossWaitsForReadinessAndHonorsStop() async {
        var reasons: [String] = []
        coordinator.testSessionStart = { reasons.append($0); return true }
        _ = await coordinator.startKanata()
        let generation = coordinator.sessionIntentGeneration
        let cause = "tap-disabled-observed"
        coordinator.testSessionWakeReady = { false }
        coordinator.testSessionWakeWait = { [self] in
            XCTAssertEqual(reasons, ["Manual start"], "a held key or a password field is waited for, not given up on")
            coordinator.testSessionWakeReady = { true }
        }
        let waited = await coordinator.resumeAfterCaptureLoss(cause: cause, generation: generation, nonce: UUID().uuidString, deadline: .now)
        XCTAssertEqual(waited, .resumed)
        let resumed = await coordinator.resumeAfterCaptureLoss(cause: cause, generation: generation, nonce: UUID().uuidString)
        XCTAssertEqual(resumed, .resumed)
        XCTAssertEqual(coordinator.tapRecoveryBudget.decision(now: .now, access: .granted), .cooldown)
        coordinator.testSessionStop = { true }
        _ = await coordinator.turnOff(reason: "Test")
        let stale = await coordinator.resumeAfterCaptureLoss(cause: cause, generation: generation, nonce: UUID().uuidString)
        XCTAssertEqual(stale, .superseded)
        XCTAssertEqual(reasons, ["Manual start", "System wake", cause])
    }

    func testCaptureSupervisorProbesBeforeRetryAndPreservesAdmissionFailure() async {
        let cause = "tap-disabled-observed"
        let report = SessionRuntimeReport(
            nonce: UUID().uuidString, pid: 100, uid: 501, state: .failed,
            accessibility: true, effectiveInputAccess: true, tapActive: false,
            inputCount: 2, outputCount: 2, timestamp: Date(), failure: cause
        )
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        let generation = coordinator.sessionIntentGeneration
        coordinator.testSessionWakeReady = { true }
        var errors: [String] = []
        coordinator.onError = { if let message = $0 { errors.append(message) } }
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return false }
        var allowed = false
        coordinator.testSessionCapabilityProbe = {
            .init(runtimeAccessibility: allowed, keyAccess: allowed, source: "fixture", timestamp: report.timestamp)
        }
        let denied = await coordinator.handleCaptureLoss(report: report, cause: cause, generation: generation)
        XCTAssertTrue(denied)
        XCTAssertEqual(starts, 0)
        XCTAssertTrue(errors.last?.contains("System Settings") == true)
        allowed = true
        let attempted = await coordinator.handleCaptureLoss(report: report, cause: cause, generation: generation)
        XCTAssertFalse(attempted, "A silent failure keeps the manual recovery message")
        let repeated = await coordinator.handleCaptureLoss(report: report, cause: cause, generation: generation)
        XCTAssertTrue(repeated, "Replayed supervision must not overwrite an admission error")
        XCTAssertEqual(starts, 1)
    }

    func testWakeBeforeTerminalReportResumesFreshAdmission() async {
        var reasons: [String] = []
        coordinator.testSessionStart = { reasons.append($0); return true }
        _ = await coordinator.startKanata()
        coordinator.testSessionWakeReady = { true }
        coordinator.sessionWakeEpoch = 1
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: false
        )
        XCTAssertTrue(resumed)
        XCTAssertEqual(reasons, ["Manual start", "System wake"])
    }

    func testSleepWaitsForWakeAndReadySession() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        var ready = false
        var waits = 0
        coordinator.testSessionWakeReady = { ready }
        coordinator.testSessionWakeWait = { [self] in
            XCTAssertEqual(starts, 1)
            XCTAssertTrue(coordinator.isRecoveringFromSystemWake)
            let transient = await coordinator.isInTransientRuntimeStartupWindow()
            XCTAssertTrue(transient)
            waits += 1
            if waits == 1 { coordinator.sessionWakeEpoch += 1 }
            else { ready = true }
        }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: false
        )
        XCTAssertTrue(resumed)
        XCTAssertEqual(waits, 2)
        XCTAssertEqual(starts, 2)
        XCTAssertFalse(coordinator.isRecoveringFromSystemWake)
        XCTAssertNil(coordinator.sessionWakeRecovery)
    }

    func testWakeRecoveryPublishesCheckingWithoutPermissionOrHealthPolling() async {
        _ = await coordinator.startKanata()
        let controller = MainAppStateController()
        controller.configure(serviceLifecycle: coordinator, observeRuntime: false, onSystemHealthy: {})
        controller.setValidator(StubSystemValidator(context: SystemContextBuilder(componentsInstalled: true).build()))
        controller.configureStartupGateTestingState(permissionsOverride: {
            XCTFail("Normal wake recovery must not probe locked-session permissions")
            return SystemContextBuilder().build().permissions
        }, healthOverride: {
            XCTFail("Normal wake recovery must not validate a retired worker")
            return .init(isRunning: false, isResponding: false, inputCaptureReady: false)
        })
        defer { controller.resetStartupGateTestingState() }
        coordinator.testSessionWakeReady = { false }
        coordinator.testSessionWakeWait = { [self] in
            await controller.revalidate()
            XCTAssertEqual(controller.validationState, .checking)
            XCTAssertTrue(controller.issues.isEmpty)
            XCTAssertEqual(controller.lastAdaptedState, .initializing)
            coordinator.setTerminationPreparationActive(true)
            XCTAssertFalse(coordinator.isRecoveringFromSystemWake)
        }
        _ = await coordinator.resumeAfterSystemWake(expectedGeneration: coordinator.sessionIntentGeneration,
                                                    launchWakeEpoch: 0, wakeAlreadyObserved: true)
        XCTAssertNil(coordinator.sessionWakeRecovery)
    }

    func testManualStopWhileSleepingPreventsWakeRestart() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.testSessionStop = { true }
        _ = await coordinator.startKanata()
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionWakeWait = { [self] in
            _ = await coordinator.turnOff(reason: "Test")
            coordinator.sessionWakeEpoch += 1
        }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: false
        )
        XCTAssertFalse(resumed)
        XCTAssertEqual(starts, 1)
    }

    func testWorkerObservedWakeDoesNotRequireSecondNotification() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        coordinator.testSessionWakeReady = { true }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: true
        )
        XCTAssertTrue(resumed)
        XCTAssertEqual(starts, 2)
    }

    func testQuitWhileWaitingForWakePreventsRestart() async {
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionWakeWait = { [self] in coordinator.setTerminationPreparationActive(true) }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: false
        )
        XCTAssertFalse(resumed)
    }

    func testWakeRetriesHeldKeyRaceWithoutCancellingRecoveryTask() async {
        var starts = 0
        coordinator.testSessionStart = { [self] _ in
            starts += 1
            if starts == 2 {
                // Production cleanup cancels the worker supervisor. It must no
                // longer own the task that is waiting to retry wake recovery.
                XCTAssertNil(coordinator.sessionSupervisionTask)
                coordinator.sessionSupervisionTask?.cancel()
                coordinator.sessionWakeRetryGeneration = coordinator.sessionIntentGeneration
                return false
            }
            return true
        }
        _ = await coordinator.startKanata()
        coordinator.testSessionWakeReady = { true }
        var waits = 0
        coordinator.testSessionWakeWait = { waits += 1 }
        var resumed = false
        let recovery = Task { @MainActor [self] in
            resumed = await coordinator.resumeAfterSystemWake(expectedGeneration: coordinator.sessionIntentGeneration,
                                                              launchWakeEpoch: 0, wakeAlreadyObserved: true)
        }
        // The current supervisor calls recovery on its own task in production.
        coordinator.sessionSupervisionTask = recovery
        _ = await completion(of: recovery, fallback: ())
        XCTAssertTrue(resumed)
        XCTAssertEqual(starts, 3)
        XCTAssertEqual(waits, 1)
        XCTAssertNil(coordinator.sessionWakeRetryGeneration)
    }

    func testStopAndQuitDuringHeldKeyRetryPreventAnotherLaunch() async {
        for quit in [false, true] {
            coordinator.setTerminationPreparationActive(false)
            var starts = 0
            coordinator.testSessionStart = { [self] _ in
                starts += 1
                if starts == 1 { return true }
                coordinator.sessionWakeRetryGeneration = coordinator.sessionIntentGeneration
                return false
            }
            coordinator.testSessionStop = { true }
            _ = await coordinator.startKanata()
            coordinator.testSessionWakeReady = { true }
            coordinator.testSessionWakeWait = { [self] in
                if quit { coordinator.setTerminationPreparationActive(true) }
                else { _ = await coordinator.turnOff(reason: "Test") }
            }
            let resumed = await coordinator.resumeAfterSystemWake(
                expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: true
            )
            XCTAssertFalse(resumed)
            XCTAssertEqual(starts, 2)
        }
    }

    func testWakeDoesNotRetryUnrelatedFailureOrStaleRetryEvidence() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return starts == 1 }
        _ = await coordinator.startKanata()
        coordinator.sessionWakeRetryGeneration = coordinator.sessionIntentGeneration
        coordinator.testSessionWakeReady = { true }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0, wakeAlreadyObserved: true
        )
        XCTAssertFalse(resumed)
        XCTAssertEqual(starts, 2)
    }

    func testWakeRetryRequiresOwnedHeldKeyFailureAndCompletedCleanup() {
        func report(_ failure: String) -> SessionRuntimeReport {
            SessionRuntimeReport(nonce: "owned", pid: 123, uid: 502, state: .failed,
                                 accessibility: true, effectiveInputAccess: true, tapActive: false,
                                 inputCount: 0, outputCount: 0, failure: failure)
        }
        let held = report("managed-caps-activation-refused: physicalKeysHeld")
        XCTAssertTrue(ServiceLifecycleCoordinator.canRetryWakeStartup(held, nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(held, nonce: "owned", pid: 123, uid: 502, cleanedUp: false))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(held, nonce: "other", pid: 123, uid: 502, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(held, nonce: "owned", pid: 456, uid: 502, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(held, nonce: "owned", pid: 123, uid: 501, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(report("managed-caps-restoration-pending"), nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(nil, nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
    }

    func testWakeStartupRetriesLateWakeOnlyAfterOwnedCleanup() {
        func report(_ state: SessionRuntimeReport.State, reason: String) -> SessionRuntimeReport {
            SessionRuntimeReport(nonce: "owned", pid: 123, uid: 502, state: state,
                                 accessibility: true, effectiveInputAccess: true, tapActive: false,
                                 inputCount: 0, outputCount: 0,
                                 failure: state == .failed ? "managed-caps-restoration-pending" : reason,
                                 retirementReason: reason)
        }
        for state in [SessionRuntimeReport.State.stopped, .failed] {
            let wake = report(state, reason: "system-wake-observed")
            XCTAssertTrue(ServiceLifecycleCoordinator.canRetryWakeStartup(wake, nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
            XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(wake, nonce: "owned", pid: 123, uid: 502, cleanedUp: false))
            XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(wake, nonce: "other", pid: 123, uid: 502, cleanedUp: true))
            XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(report(state, reason: "system-will-sleep"), nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
        }
        XCTAssertFalse(ServiceLifecycleCoordinator.canRetryWakeStartup(report(.running, reason: "system-wake-observed"), nonce: "owned", pid: 123, uid: 502, cleanedUp: true))
    }

    func testScreenWakeResumesWithoutWaitingForSystemWake() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        let retired = Date()
        coordinator.observeSessionWake(NSWorkspace.screensDidWakeNotification, at: retired.addingTimeInterval(1))
        coordinator.testSessionWakeReady = { true }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0,
            wakeAlreadyObserved: false, retiredAt: retired
        )
        XCTAssertTrue(resumed)
        XCTAssertEqual(starts, 2)
    }

    func testEarlierScreenWakeCannotResumeLaterSleepAndStillWaitsForReadiness() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        let retired = Date()
        coordinator.observeSessionWake(NSWorkspace.screensDidWakeNotification, at: retired.addingTimeInterval(-1))
        var ready = false
        var waits = 0
        coordinator.testSessionWakeReady = { ready }
        coordinator.testSessionWakeWait = { [self] in
            waits += 1
            XCTAssertEqual(starts, 1)
            if waits == 1 {
                coordinator.observeSessionWake(NSWorkspace.sessionDidBecomeActiveNotification, at: retired.addingTimeInterval(1))
            } else { ready = true }
        }
        let resumed = await coordinator.resumeAfterSystemWake(
            expectedGeneration: coordinator.sessionIntentGeneration, launchWakeEpoch: 0,
            wakeAlreadyObserved: false, retiredAt: retired
        )
        XCTAssertTrue(resumed)
        XCTAssertEqual(waits, 2)
        XCTAssertEqual(starts, 2)
    }

    /// Cleaning up deletes the worker's report, so the reason has to be read first. A start that was replaced
    /// while it cleaned up has nothing to say.
    func testAFailedStartSaysWhyUnlessItWasReplaced() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var errors: [String] = []
        coordinator.testSessionStart = { _ in true }
        coordinator.testSessionStop = { true }
        coordinator.onError = { if let message = $0 { errors.append(message) } }
        for replaced in [false, true] {
            _ = await coordinator.startKanata()
            errors = []
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("report.json")
            let report = SessionRuntimeReport(nonce: "earlier", pid: 123, uid: getuid(), state: .failed,
                                              accessibility: true, effectiveInputAccess: true, tapActive: false,
                                              inputCount: 0, outputCount: 0, failure: "made-up-failure")
            try JSONEncoder().encode(report).write(to: url)
            coordinator.sessionReportURL = url
            await coordinator.settleFailedStart(
                pid: 456, nonce: "owned", generation: coordinator.sessionIntentGeneration, reason: "person"
            ) { [self] in
                try? FileManager.default.removeItem(at: directory)
                coordinator.sessionReportURL = nil
                if replaced { await coordinator.turnOff(reason: "person") }
                return true
            }
            let why = ServiceLifecycleCoordinator.sessionFailureRecoveryMessage("made-up-failure")
            XCTAssertEqual(errors.count, replaced ? 0 : 1)
            XCTAssertEqual(errors.allSatisfy { $0.contains(why) }, true, "\(errors)")
        }
    }

    func testStartupSleepArmsRecoveryAndWaitsForFreshWake() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        let retired = Date()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0,
                                          failure: "system-will-sleep")
        coordinator.testSessionWakeReady = { true }
        coordinator.testSessionWakeWait = { [self] in
            XCTAssertEqual(starts, 1)
            coordinator.observeSessionWake(NSWorkspace.didWakeNotification, at: retired.addingTimeInterval(1))
        }
        XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                     generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
        _ = await completion(of: recovery, fallback: ())
        XCTAssertEqual(starts, 2)
    }

    func testStartupSessionChangeRecoversOnlyAfterConsoleReadiness() async {
        for reason in ["session-resigned-active", "console-session-change-observed", "console-session-inactive"] {
            var starts = 0
            coordinator.testSessionStart = { _ in starts += 1; return true }
            _ = await coordinator.startKanata()
            let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                              accessibility: true, effectiveInputAccess: true, tapActive: false,
                                              inputCount: 0, outputCount: 0, failure: reason)
            var ready = false
            coordinator.testSessionWakeReady = { ready }
            coordinator.testSessionWakeWait = { XCTAssertEqual(starts, 1); ready = true }
            XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                         generation: coordinator.sessionIntentGeneration, cleanedUp: true))
            guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
            _ = await completion(of: recovery, fallback: ())
            XCTAssertEqual(starts, 2)
        }
    }

    func testHeldKeyStartupWaitsForReleaseThenResumesAutomatically() async {
        var starts = 0
        var errors: [String] = []
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.onError = { if let error = $0 { errors.append(error) } }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0,
                                          failure: "managed-caps-activation-refused: physicalKeysHeld")
        var ready = false
        coordinator.testSessionWakeReady = { ready }
        coordinator.testSessionWakeWait = { [self] in
            XCTAssertEqual(starts, 1)
            XCTAssertTrue(coordinator.isRecoveringFromSystemWake)
            XCTAssertTrue(errors.isEmpty)
            ready = true
        }
        XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                     generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
        _ = await completion(of: recovery, fallback: ())
        XCTAssertEqual(starts, 2)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertNil(coordinator.sessionWakeRecovery)
    }

    /// Air, 2026-10-18 12:01: KeyPath launched while the screen was locked
    /// (loginwindow held Secure Input). Startup was refused as terminal and the
    /// setup wizard opened instead of resuming after unlock.
    func testSecureInputStartupWaitsForUnlockThenResumesAutomatically() async {
        var starts = 0
        var errors: [String] = []
        coordinator.testSessionStart = { _ in starts += 1; return true }
        coordinator.onError = { if let error = $0 { errors.append(error) } }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .secureInput,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0)
        var ready = false
        coordinator.testSessionWakeReady = { ready }
        coordinator.testSessionWakeWait = { [self] in
            XCTAssertEqual(starts, 1)
            XCTAssertTrue(coordinator.isRecoveringFromSystemWake)
            XCTAssertTrue(errors.isEmpty)
            ready = true
        }
        XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                     generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
        _ = await completion(of: recovery, fallback: ())
        XCTAssertEqual(starts, 2)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertNil(coordinator.sessionWakeRecovery)
    }

    func testOnlySecureInputCountsAsAPauseByMacOSAndItClearsOnResume() async {
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .secureInput,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0)
        var blockers: [String?] = ["held-keys", "secure-input", "secure-input", "held-keys", nil]
        var paused: [Date?] = []
        coordinator.testSessionWakeBlocker = { blockers.removeFirst() }
        coordinator.testSessionWakeWait = { [self] in paused.append(coordinator.secureInputPause?.since) }
        XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                     generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
        _ = await completion(of: recovery, fallback: ())
        XCTAssertEqual(paused.map { $0 != nil }, [false, true, true, false])
        XCTAssertEqual(paused[1], paused[2], "One pause keeps its start time")
        XCTAssertNil(coordinator.secureInputPause)
    }

    func testAnOlderRecoveryCannotClearANewerPause() {
        let older = UUID(), newer = UUID()
        coordinator.setSecureInputPause(true, recovery: older)
        coordinator.setSecureInputPause(true, recovery: newer)
        coordinator.setSecureInputPause(false, recovery: older)
        XCTAssertEqual(coordinator.secureInputPause?.id, newer)
        coordinator.setSecureInputPause(false, recovery: newer)
        XCTAssertNil(coordinator.secureInputPause)
    }

    func testSecureInputStartupRejectsUnownedEvidenceAndIncompleteCleanup() async {
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .secureInput,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0)
        let generation = coordinator.sessionIntentGeneration
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                      generation: generation, cleanedUp: false))
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "other", pid: 123,
                                                                      generation: generation, cleanedUp: true))
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 456,
                                                                      generation: generation, cleanedUp: true))
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                      generation: generation &+ 1, cleanedUp: true))
    }

    func testHeldKeyStartupCannotRestartAfterQuit() async {
        var starts = 0
        coordinator.testSessionStart = { _ in starts += 1; return true }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0,
                                          failure: "managed-caps-activation-refused: physicalKeysHeld")
        coordinator.testSessionWakeReady = { false }
        coordinator.testSessionWakeWait = { [self] in coordinator.setTerminationPreparationActive(true) }
        XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                     generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
        _ = await completion(of: recovery, fallback: ())
        XCTAssertEqual(starts, 1)
        XCTAssertNil(coordinator.sessionWakeRecovery)
    }

    /// Regression (mini, 2026-12-24): a second save landed while the worker was
    /// restarting for the first, and remapping stayed off until a relaunch.
    func testSaveDuringStartupRestartsAndIsBounded() async {
        for reason in [SessionCapsRuntimeSupport.profileChangedReason,
                       "managed-caps-config-changed-during-validation",
                       "managed-caps-activation-refused: configIdentity"]
        {
            var starts = 0
            coordinator.testSessionStart = { _ in starts += 1; return true }
            _ = await coordinator.startKanata()
            coordinator.testSessionWakeReady = { true }
            let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                              accessibility: true, effectiveInputAccess: true, tapActive: false,
                                              inputCount: 0, outputCount: 0, failure: reason)
            let generation = coordinator.sessionIntentGeneration
            for attempt in 1 ... ServiceLifecycleCoordinator.maximumConfigRaceRetries {
                XCTAssertTrue(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                             generation: generation, cleanedUp: true))
                guard let recovery = coordinator.sessionSupervisionTask else { return XCTFail("Recovery was not armed") }
                _ = await completion(of: recovery, fallback: ())
                XCTAssertEqual(starts, attempt + 1)
            }
            XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                          generation: generation, cleanedUp: true),
                           "A profile that never settles must reach the manual remedy")
        }
        XCTAssertFalse(ServiceLifecycleCoordinator.isStartupConfigurationRace(SessionCapsRuntimeSupport.ownershipLostReason))
        XCTAssertFalse(ServiceLifecycleCoordinator.isStartupConfigurationRace(nil))
    }

    func testInterruptedStartupRejectsUnownedEvidenceAndIncompleteCleanup() async {
        coordinator.testSessionStart = { _ in true }
        _ = await coordinator.startKanata()
        let report = SessionRuntimeReport(nonce: "owned", pid: 123, uid: getuid(), state: .failed,
                                          accessibility: true, effectiveInputAccess: true, tapActive: false,
                                          inputCount: 0, outputCount: 0, failure: "system-will-sleep")
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                      generation: coordinator.sessionIntentGeneration, cleanedUp: false))
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "other", pid: 123,
                                                                      generation: coordinator.sessionIntentGeneration, cleanedUp: true))
        XCTAssertFalse(coordinator.scheduleInterruptedStartupRecovery(report, nonce: "owned", pid: 123,
                                                                      generation: coordinator.sessionIntentGeneration &+ 1, cleanedUp: true))
        XCTAssertFalse(ServiceLifecycleCoordinator.isRecoverableSessionBoundary("console-observation-unavailable"))
        XCTAssertFalse(ServiceLifecycleCoordinator.isRecoverableSessionBoundary("managed-caps-ownership-lost"))
    }

    func testShutdownDoesNotEscalateWhileMutationIsStillJoining() async {
        var signals = 0
        var waits = 0
        let exited = await ServiceLifecycleCoordinator.awaitGracefulSessionExit(
            isTerminated: { false }, sendTermination: { signals += 1 }, wait: { waits += 1 }
        )
        XCTAssertFalse(exited)
        XCTAssertEqual(signals, 1)
        XCTAssertEqual(waits, 600)
    }

    func testShutdownCompletesAfterMutationJoinsWithoutAnotherSignal() async {
        var signals = 0
        var waits = 0
        let exited = await ServiceLifecycleCoordinator.awaitGracefulSessionExit(
            isTerminated: { waits == 3 }, sendTermination: { signals += 1 }, wait: { waits += 1 }
        )
        XCTAssertTrue(exited)
        XCTAssertEqual(signals, 1)
        XCTAssertEqual(waits, 3)
    }
}
