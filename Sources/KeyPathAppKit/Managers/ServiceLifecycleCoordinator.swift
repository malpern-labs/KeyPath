import AppKit
import Foundation
import KeyPathCore
import KeyPathInstallationWizard
import KeyPathPermissions
import KeyPathRulesCore
import KeyPathWizardCore
import Observation

/// Manages the lifecycle of the Kanata runtime service (start, stop, restart, status).
///
/// Owns the unprivileged session application and its readiness evidence.
@MainActor
@Observable
final class ServiceLifecycleCoordinator {
    var sessionApplication: NSRunningApplication?
    var sessionReportURL: URL? {
        didSet { sessionReportReader = sessionReportURL.map(SessionReportReader.init) }
    }

    private(set) var sessionReportReader: SessionReportReader?
    var sessionNonce: String?
    /// The managed-Caps intermediate the current session was launched with.
    var sessionCapsIntermediate: UInt32?
    /// Why the current session runs with Caps Lock rules paused, worded for
    /// the user; nil when Caps is managed, not needed, or turned off.
    var sessionCapsPaused: String?
    /// One-time notice for the session start that follows (shown as a warning).
    var sessionCapsNotice: String?
    /// The chosen Caps keyboard disconnected while its session ran. Cleared
    /// once Caps runs on a keyboard again or the user changes the setup.
    var sessionCapsDisconnectedName: String?
    /// Watches for that keyboard to come back at the same port.
    var sessionCapsReconnectTask: Task<Void, Never>?
    var sessionOutputsRecovered = false
    private(set) var sessionConfigurationAdmission: KanataHostBridgeValidationResult?
    var sessionSupervisionTask: Task<Void, Never>?
    var sessionCleanupTask: Task<Void, Never>?
    let invalidatePermissionSnapshot: @Sendable () async -> Void
    var sessionTerminationGuard: SessionCapsMappingLease.TerminationGuard?
    var notedBursts = 0
    var tapRecoveryBudget = TapRecoveryBudget()
    /// When the running worker's report was first found late; nil while it is on time.
    var sessionLateSince: ContinuousClock.Instant?
    /// The start KeyPath is working on: one that was asked for, from the request until it is over, or its
    /// own replacement of a lost worker, with the waits and the cleanup before it. Set by `whileBringingOn`.
    /// Stop and every newer start have another number, so this can't outlive what it describes.
    var bringingOn: UInt64?
    var capsSelections = SessionCapsSelectionStore.shared
    var capsSetupPicksKeyboard: @Sendable () -> Bool = ServiceLifecycleCoordinator.capsSetupPicksKeyboard
    var sessionWakeRecoveryRevision: UInt64 = 0
    var sessionWakeRecovery: (generation: UInt64, id: UUID)?
    var isRecoveringFromSystemWake: Bool {
        guard let recovery = sessionWakeRecovery else { return false }
        return recovery.generation == sessionIntentGeneration && sessionWantsRunning
            && recoveryRefusalForStartup == nil && sessionConfigurationRefusal == nil
    }

    struct SecureInputPause: Equatable {
        let id: UUID
        let since: Date
    }

    /// Set while remapping waits for macOS Secure Input to end. Owned by the
    /// recovery that is waiting, so an older one cannot clear a newer pause.
    private(set) var secureInputPause: SecureInputPause?

    func setSecureInputPause(_ paused: Bool, recovery id: UUID) {
        if paused {
            guard secureInputPause?.id != id else { return }
            secureInputPause = SecureInputPause(id: id, since: Date())
        } else {
            guard secureInputPause?.id == id else { return }
            secureInputPause = nil
        }
        notifyStateChanged()
    }

    var sessionWakeEpoch: UInt64 = 0
    var sessionLaunchWakeEpoch: UInt64 = 0
    /// Set only after an owned held-key startup refusal has been fully cleaned up.
    var sessionWakeRetryGeneration: UInt64?
    /// Restarts already spent on saves that landed during startup.
    var sessionConfigRaceRetry: (generation: UInt64, count: Int)?
    var sessionLastWakeSignalAt: Date?
    @ObservationIgnored private var sessionWakeObservationTasks: [Task<Void, Never>] = []
    // Process ownership is serialized across suspension points, independently of
    // configuration persistence. Intent changes immediately, before admission.
    let sessionOperationGate = ConfigurationOperationGate()
    private(set) var sessionIntentGeneration: UInt64 = 0
    private var turnedOffByPerson = false
    /// The person turned remapping off and nothing has started it since. The one answer
    /// to this: every screen that shows a stopped runtime asks here if it is a fault.
    /// A session still owned after its stop failed is not off; it is once cleanup ends it.
    var isTurnedOff: Bool {
        turnedOffByPerson && (sessionNonce == nil || intentionalStopDepth > 0)
    }

    /// Why remapping is off for now although it is wanted. Whoever pauses it does not have to
    /// remember that it was on: `isWanted` does, and it changes only when remapping is turned on or off.
    enum Pause {
        /// These refuse a start until they end.
        case update, termination, uninstall
        /// These give way to a start, and to the pauses above.
        case practice, capsChange

        var refusesStarts: Bool {
            self != .practice && self != .capsChange
        }
    }

    private var pauses: Set<Pause> = []
    @ObservationIgnored private var capsChanges = 0
    private var isWanted = false
    var sessionWantsRunning: Bool {
        isWanted && pauses.isEmpty
    }

    var startsSuppressed: Bool {
        pauses.contains(where: \.refusesStarts)
    }

    /// Updates hold the runtime stopped until installation ends or is aborted.
    /// Invalidate requests already waiting for lifecycle admission as well.
    func setUpdatePreparationActive(_ active: Bool) {
        setPause(.update, active: active)
    }

    /// Termination and update holds are independent: an updater abort must not
    /// release starts while graceful Quit is still waiting for its cleanup.
    func setTerminationPreparationActive(_ active: Bool) {
        setPause(.termination, active: active)
    }

    /// Ending the last of these turns remapping back on if it is still wanted, so that an update,
    /// Quit or uninstall that stops partway does not leave it off.
    func setPause(_ pause: Pause, active: Bool) {
        precondition(pause.refusesStarts, "pauses that give way have functions of their own")
        if active {
            guard pauses.insert(pause).inserted else { return }
            pauses = pauses.filter(\.refusesStarts)
            sessionIntentGeneration &+= 1
        } else {
            guard pauses.remove(pause) != nil else { return }
            startIfWanted(reason: "No longer paused")
        }
    }

    /// For whatever stopped remapping on purpose and is now over. A worker that was lost comes back
    /// through `comeBackIfWanted` instead, which limits how often.
    private func startIfWanted(reason: String) {
        guard sessionWantsRunning else { return }
        let generation = sessionIntentGeneration
        // Not part of the caller's task: that may be cancelled, or hold the gate this needs.
        Task.detached { [weak self] in await self?.start(ifCurrent: generation, reason: reason) }
    }

    /// One step on the main actor, so nobody can turn remapping off between the check and the start.
    private func start(ifCurrent generation: UInt64, reason: String) async {
        // A request made before this runs takes its place.
        guard sessionStartIsCurrent(generation) else { return }
        await startKanata(reason: reason)
    }

    /// For a practice that could not turn remapping back on itself.
    func endPracticePause() {
        pauses.remove(.practice)
        comeBackIfWanted(detail: "practice ended")
    }

    /// Practice turns remapping back on by starting it, or else calls `endPracticePause`.
    func pauseForPractice() async -> Bool {
        if !startsSuppressed { pauses.insert(.practice) }
        return await requestSessionOperation(.stop("Home row practice"))
    }

    enum SessionLifecycleOperation: Sendable {
        case start(String), stop(String), restart(String)
    }

    func sessionStartIsCurrent(_ generation: UInt64) -> Bool {
        !startsSuppressed && generation == sessionIntentGeneration && sessionWantsRunning && !Task.isCancelled
    }

    #if DEBUG
        // Keep default test-host operations inert. An explicit nil lets a lifecycle
        // test exercise the real path, which still refuses worker launches in tests.
        @ObservationIgnored var testSessionStart: (@MainActor (String) async -> Bool)?
        @ObservationIgnored var testSessionStop: (@MainActor () async -> Bool)?
        var testSessionCurrentReport: (() -> SessionRuntimeReport?)?
        var testSessionCapabilityProbe: (() async -> PermissionOracle.RuntimeKeyAccess?)?
        var testSessionConfigurationValidation: (() -> KanataHostBridgeValidationResult)?
        var testSessionRequestObserved: ((UInt64) -> Void)?
        var testSessionRunningReadiness: (@MainActor () async -> Bool)?
        var testSessionSupervisionStarted: ((UInt64) -> Void)?
        var testSessionCapsRecovery: (() async throws -> Void)?
        var testSessionCapsPreparation: (() async throws -> Void)?
        var testSessionWakeReady: (() -> Bool)?
        var testSessionWakeBlocker: (() -> String?)?
        var testSessionWakeWait: (() async -> Void)?
        var testSessionCleanupWait: ((Duration) async -> Void)?
    #endif

    /// The old worker is being replaced, or a new one launched. Only a start sets it.
    private(set) var isStartingKanata = false {
        didSet {
            if oldValue != isStartingKanata { publishCurrentRuntimeValidationState() }
        }
    }

    @ObservationIgnored private var remappingOnSince: Date?
    /// The last worker whose end the supervisor has dealt with.
    @ObservationIgnored var sessionEndSeen: String?
    /// The cleanup after a worker has failed often enough that it may never succeed. It still goes on.
    var sessionCleanupIsLate = false

    /// A completed recovery refusal survives absence of a worker report.
    var sessionRecoveryRefusal: String?

    var recoveryRefusalForStartup: String? {
        if let report = currentSessionReport(), report.state == .running, report.tapActive { return nil }
        return sessionRecoveryRefusal
    }

    /// Nested stops and their trailing grace suppress transient reload failures.
    private var intentionalStopDepth = 0
    private var stopGraceUntil: Date?
    private let intentionalStopGrace: TimeInterval = 2.0

    /// True during an intentional stop or its trailing grace period.
    var isIntentionalTransitionInProgress: Bool {
        if intentionalStopDepth > 0 { return true }
        if let until = stopGraceUntil, Date() < until { return true }
        return false
    }

    /// True while the runtime is deliberately moving between executable instances.
    /// Reload failures during this window are expected transport churn, not user-facing
    /// configuration failures: the old TCP server can disappear while stale-runtime
    /// recovery replaces it with the newly bundled process.
    var isRuntimeTransitionInProgress: Bool {
        isStartingKanata || isIntentionalTransitionInProgress
    }

    // MARK: - Callbacks (set by RuntimeCoordinator after init)

    /// Called when an error should be surfaced to the UI.
    var onError: ((String?) -> Void)?
    /// Remapping is on and watched, which also proves that KeyPath has the access it needs.
    var onRemappingStarted: (() -> Void)?

    /// Called when a warning should be surfaced to the UI.
    var onWarning: ((String?) -> Void)?

    /// Called to notify the UI of a state change.
    var onStateChanged: (() -> Void)?

    struct RuntimeValidationState: Equatable, Sendable {
        let isHealthy: Bool
        let recoveryRevision: UInt64
    }

    @ObservationIgnored private var validationUpdates: AsyncStream<RuntimeValidationState>.Continuation?
    private var publishedValidationState: RuntimeValidationState?

    /// MainAppStateController consumes the latest state while its validation is in flight.
    func runtimeValidationUpdates() -> AsyncStream<RuntimeValidationState> {
        validationUpdates?.finish()
        let (updates, continuation) = AsyncStream.makeStream(
            of: RuntimeValidationState.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        validationUpdates = continuation
        publishedValidationState = nil
        publishCurrentRuntimeValidationState()
        return updates
    }

    func notifyStateChanged() {
        publishCurrentRuntimeValidationState()
        onStateChanged?()
    }

    private func publishCurrentRuntimeValidationState() {
        guard validationUpdates != nil else { return }
        publishRuntimeValidationState(report: currentSessionReport())
    }

    func publishRuntimeValidationState(report: SessionRuntimeReport?) {
        guard let validationUpdates else { return }
        let state = RuntimeValidationState(
            isHealthy: !isStartingKanata && Self.isRunning(report),
            recoveryRevision: sessionWakeRecoveryRevision
        )
        guard publishedValidationState != state else { return }
        publishedValidationState = state
        if case .terminated = validationUpdates.yield(state) { self.validationUpdates = nil }
    }

    /// Called at each session start with what admission learned about Caps
    /// Lock (phase 4d); `RuntimeCoordinator` hands it to the rules manager.
    var onAdmissionEnvironment: ((AdmissionEngine.Environment) -> Void)?

    /// The admission engine's blocking sentences for the rules on disk (phase
    /// 4e), so a refused start names the rule. Wired by `RuntimeCoordinator`.
    var admissionAttribution: (() -> [String])?

    /// The bridge's result as one sentence, attributed when the engine can.
    func refusalMessage(_ result: KanataHostBridgeValidationResult) -> String? {
        SessionConfigurationRefusal.message(result, attribution: admissionAttribution?() ?? [])
    }

    // MARK: - Init

    init(
        invalidatePermissionSnapshot: @escaping @Sendable () async -> Void = {
            await SystemStateProvider.shared.invalidatePermissionSnapshot()
        }
    ) {
        self.invalidatePermissionSnapshot = invalidatePermissionSnapshot
        #if DEBUG
            if TestEnvironment.isRunningTests {
                testSessionStart = { _ in false }
                testSessionStop = { true }
            }
        #endif
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification]
        {
            let notifications = NSWorkspace.shared.notificationCenter.notifications(named: name)
            sessionWakeObservationTasks.append(Task { [weak self] in
                for await _ in notifications {
                    guard !Task.isCancelled else { return }
                    self?.observeSessionWake(name)
                }
            })
        }
    }

    /// The app's composition root binds the runtime that owns the worker.
    /// Additional coordinator instances must leave process-wide providers alone.
    func registerRuntimeProviders() {
        ServiceHealthChecker.shared.configureSessionReadinessProvider { [weak self] in
            guard let report = await self?.currentSessionReport() else {
                return KanataRuntimeReadiness(isRunning: false, isResponding: false, inputCaptureReady: false)
            }
            let running = report.state == .running && report.tapActive
            let responding = running ? await SystemStateProvider.shared.isEngineSocketResponding(path: report.controlSocketPath, timeoutMs: 300) : false
            return KanataRuntimeReadiness(isRunning: running, isResponding: responding, inputCaptureReady: running)
        }
        Task { [weak self] in
            await SystemStateProvider.shared.configureRuntimeKeyAccessProvider { [weak self] in
                await self?.sessionRuntimeKeyAccess()
            }
        }
    }

    func observeSessionWake(_ name: Notification.Name, at date: Date = Date()) {
        guard [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
               NSWorkspace.sessionDidBecomeActiveNotification].contains(name) else { return }
        sessionWakeEpoch &+= 1
        sessionLastWakeSignalAt = date
        AppLogger.shared.info("[SessionRuntime] Recovery wake signal: \(name.rawValue)")
    }

    deinit {
        sessionWakeObservationTasks.forEach { $0.cancel() }
        validationUpdates?.finish()
    }

    // MARK: - Start / Stop / Restart

    @discardableResult
    func startKanata(reason: String = "Manual start") async -> Bool {
        await requestSessionOperation(.start(reason))
    }

    /// Stop for an update, Quit or uninstall. Ending that pause with `setPause` turns remapping back on if it is
    /// still wanted. Besides this there are only `pauseForPractice`, `changeCapsSelection` and `turnOff`, so
    /// nothing can stop remapping without saying whether it is to come back.
    @discardableResult
    func stop(for pause: Pause) async -> Bool {
        setPause(pause, active: true)
        return await requestSessionOperation(.stop("Paused for \(pause)"))
    }

    /// Stop because the person asked, not to pause, update or quit.
    @discardableResult
    func turnOff(reason: String) async -> Bool {
        turnedOffByPerson = true
        isWanted = false
        return await requestSessionOperation(.stop(reason))
    }

    @discardableResult
    func restartKanata(reason: String = "Manual restart") async -> Bool {
        await requestSessionOperation(.restart(reason))
    }

    /// A preference change cannot race an owned Caps lease or a queued launch.
    /// Restore first, then verify the proposed selection, then commit consent.
    func changeCapsSelection(verify: @escaping @Sendable () async throws -> Void,
                             commit: @escaping @MainActor @Sendable () throws -> Void) async -> Bool
    {
        guard !startsSuppressed, !Task.isCancelled else { return false }
        sessionIntentGeneration &+= 1
        let generation = sessionIntentGeneration
        pauses.remove(.practice)
        pauses.insert(.capsChange)
        do {
            return try await sessionOperationGate.withOperation { [self] _ in
                guard await generation == sessionIntentGeneration else { return false }
                guard await stopSessionAdmitted(reason: "Caps Lock setup changed") else { return false }
                try await verify()
                return try await commitCapsSelection(generation: generation, commit: commit)
            }
        } catch {
            onError?(String(localized: "Caps Lock setup could not be changed safely. Existing selection and recovery records were preserved."))
            return false
        }
    }

    /// A change to the Caps Lock setting, from the moment it was asked for. Two can overlap: the first to end
    /// must not turn remapping back on, because that start would take the place of the change still waiting.
    func whileChangingCaps(_ change: () async -> Bool) async -> Bool {
        capsChanges += 1
        let changed = await change()
        capsChanges -= 1
        if capsChanges == 0 { await resumeAfterCapsSelectionChange() }
        return changed
    }

    /// `changeCapsSelection` stops the runtime to release the Caps lease. Start it
    /// again if it is still wanted, whether the change committed or was refused,
    /// so remapping is never left off by a settings change.
    private func resumeAfterCapsSelectionChange() async {
        guard pauses.remove(.capsChange) != nil, sessionWantsRunning else { return }
        await startKanata(reason: "Caps Lock setup changed")
    }

    #if DEBUG
        func testResumeAfterCapsSelectionChange() async {
            await resumeAfterCapsSelectionChange()
        }
    #endif

    private func commitCapsSelection(generation: UInt64, commit: @MainActor () throws -> Void) throws -> Bool {
        guard generation == sessionIntentGeneration, !startsSuppressed, !Task.isCancelled else { return false }
        try commit()
        sessionCapsDisconnectedName = nil
        // An explicit choice replaces any claim of a disconnected keyboard.
        SessionCapsSelectionStore.shared.setDisplaced(nil, name: nil)
        refreshSessionConfigurationAdmission()
        notifyStateChanged()
        return true
    }

    /// `wantedAfterStop`: whether a stop leaves remapping wanted. Only ending a cancelled request does.
    private func requestSessionOperation(_ operation: SessionLifecycleOperation, wantedAfterStop: Bool = false) async -> Bool {
        if case .stop = operation {} else if startsSuppressed {
            isWanted = true
            turnedOffByPerson = false
            return false
        }
        // A request already cancelled before entry changes no intent. An accepted
        // stop must still release held outputs even if its caller later cancels.
        if case .stop = operation {} else if Task.isCancelled { return false }
        sessionIntentGeneration &+= 1
        let generation = sessionIntentGeneration
        let wasWanted = isWanted, wasTurnedOff = turnedOffByPerson
        if case .stop = operation {
            // A stop during a pause is part of the pause.
            if pauses.isEmpty { isWanted = wantedAfterStop }
        } else {
            pauses = pauses.filter(\.refusesStarts)
            isWanted = true
            turnedOffByPerson = false
            // Say again why it cannot start, if it still cannot.
            sessionRecoveryRefusal = nil
        }
        #if DEBUG
            testSessionRequestObserved?(generation)
        #endif
        if case .stop = operation {
            return await Task.detached { [self] in
                await admitSessionOperation(operation, generation: generation)
            }.value
        }
        let result = await whileBringingOn(generation) { await admitSessionOperation(operation, generation: generation) }
        if Task.isCancelled, generation == sessionIntentGeneration {
            // A cancelled queued start has already invalidated supervision of
            // the previous worker. Finish with an admitted stop, never abandon it.
            // Giving up a restart is not turning remapping off.
            _ = await requestSessionOperation(.stop("Cancelled lifecycle request"), wantedAfterStop: wasWanted)
            if generation &+ 1 == sessionIntentGeneration {
                turnedOffByPerson = wasTurnedOff
                startIfWanted(reason: "A restart was cancelled")
            }
            return false
        }
        return generation == sessionIntentGeneration && sessionWantsRunning && result
    }

    private func admitSessionOperation(_ operation: SessionLifecycleOperation, generation: UInt64) async -> Bool {
        do {
            return try await sessionOperationGate.withOperation { [self] _ in
                await performSessionOperation(operation, generation: generation)
            }
        } catch {
            return false
        }
    }

    /// Automatic recovery carries the old intent; it cannot replace a newer
    /// manual stop/start request while waiting for admission.
    func resumeSessionRuntime(expectedGeneration: UInt64, reason: String = "Secure typing ended",
                              retry: RuntimeIncident.Kind = .secureInputRetry) async -> Bool
    {
        guard sessionStartIsCurrent(expectedGeneration) else { return false }
        #if DEBUG
            testSessionRequestObserved?(expectedGeneration)
        #endif
        IncidentHistory.record(retry)
        let resumed = await Task.detached { [self] in
            await admitSessionOperation(.start(reason), generation: expectedGeneration)
        }.value
        guard sessionStartIsCurrent(expectedGeneration) else {
            IncidentHistory.record(.recoverySuperseded)
            return false
        }
        IncidentHistory.record(resumed ? .recoverySucceeded : .recoveryFailed)
        return resumed
    }

    private func performSessionOperation(_ operation: SessionLifecycleOperation, generation: UInt64) async -> Bool {
        guard generation == sessionIntentGeneration else { return false }
        switch operation {
        case let .start(reason):
            return await startSessionAdmitted(reason: reason, generation: generation)
        case let .stop(reason):
            return await stopSessionAdmitted(reason: reason)
        case let .restart(reason):
            guard await prepareSessionStart(generation: generation) else { return false }
            // From here the old worker is going, so this is a start and not a stop.
            isStartingKanata = true
            defer { isStartingKanata = false }
            guard await stopSessionAdmitted(reason: "\(reason) (stop for restart)"),
                  sessionStartIsCurrent(generation) else { return false }
            return await launchPreparedSession(reason: "\(reason) (restart)", generation: generation)
        }
    }

    /// Read the unchanged current file once per admission, before any owned stop
    /// or launch. Worker validation remains the final check at execution time.
    @discardableResult
    func refreshSessionConfigurationAdmission() -> KanataHostBridgeValidationResult {
        let result: KanataHostBridgeValidationResult
        #if DEBUG
            if let validate = testSessionConfigurationValidation {
                result = validate()
            } else if TestEnvironment.isRunningTests {
                result = .valid
            } else {
                result = readSessionConfigurationAdmission()
            }
        #else
            result = readSessionConfigurationAdmission()
        #endif
        sessionConfigurationAdmission = result
        return result
    }

    private func readSessionConfigurationAdmission() -> KanataHostBridgeValidationResult {
        let path = KeyPathConstants.Config.mainConfigPath
        guard FileManager.default.fileExists(atPath: path) else {
            return .unavailable(reason: String(localized: "User configuration is not available yet"))
        }
        return SessionCapsRuntimeSupport.validate(configPath: path, runtimeHost: .current(), requireSelection: false).result
    }

    var sessionConfigurationRefusal: String? {
        guard case .invalid = sessionConfigurationAdmission else { return nil }
        return sessionConfigurationAdmission.flatMap(refusalMessage)
    }

    /// A rejected edited file does not invalidate an already owned running tap.
    /// No-start and skipped-start paths still get current admission before UI polling.
    /// Why remapping can't start although KeyPath is set up: the rules can't be used, or Caps Lock
    /// can't be put back. Setup can't help with either. Settings says why, at Status.
    /// Reads the configuration again.
    func startRefusal() -> String? {
        configurationRefusalForStartup() ?? recoveryRefusalForStartup
    }

    /// The same answer from the last time the configuration was read, for anything that draws it.
    var knownStartRefusal: String? {
        if let report = currentSessionReport(), report.state == .running, report.tapActive { return nil }
        return sessionConfigurationRefusal ?? sessionRecoveryRefusal
    }

    func configurationRefusalForStartup() -> String? {
        if let report = currentSessionReport(), report.state == .running, report.tapActive { return nil }
        refreshSessionConfigurationAdmission()
        return sessionConfigurationRefusal
    }

    private func admitSessionConfiguration(generation: UInt64) -> Bool {
        let admission = refreshSessionConfigurationAdmission()
        guard case .valid = admission else {
            retainOwnedSessionSupervision(generation: generation)
            onError?(refusalMessage(admission))
            notifyStateChanged()
            return false
        }
        return true
    }

    /// Complete keyboard selection and parsed admission while the existing worker
    /// is still owned. A rejected setup must not interrupt its working mapping.
    private func prepareSessionStart(generation: UInt64) async -> Bool {
        guard sessionStartIsCurrent(generation) else { return false }
        do {
            try await prepareAutomaticCapsSelection(generation: generation)
        } catch {
            guard sessionStartIsCurrent(generation) else { return false }
            // No keyboard could be chosen for Caps Lock. The session still
            // starts: Caps Lock passes through and every other rule runs. The
            // launch words the pause for the user.
            AppLogger.shared.info("[Session] Caps keyboard not chosen automatically (\(error)); starting with Caps Lock rules paused")
        }
        guard sessionStartIsCurrent(generation), admitSessionConfiguration(generation: generation),
              sessionStartIsCurrent(generation) else { return false }
        return true
    }

    /// Whether a start would choose a keyboard for the saved Caps Lock rules.
    nonisolated static func capsSetupPicksKeyboard() -> Bool {
        !TestEnvironment.isRunningTests
            && SessionCapsRuntimeSupport.selectedKeyboardOnly()
            && SessionCapsRuntimeSupport.validate(configPath: KeyPathConstants.Config.mainConfigPath,
                                                  runtimeHost: .current(), requireSelection: false).managedCaps
            && !UserDefaults.standard.bool(forKey: SessionCapsRuntimeSupport.automaticSetupDisabledKey)
    }

    private func prepareAutomaticCapsSelection(generation: UInt64) async throws {
        #if DEBUG
            if let prepare = testSessionCapsPreparation {
                try await prepare()
                return
            }
        #endif
        guard capsSetupPicksKeyboard() else { return }
        let displaced = SessionCapsSelectionStore.shared.displaced?.data
        let hasCurrent = (try? SessionCapsRuntimeSupport.selectedDevice()) != nil
        // A current choice stands unless a disconnected one may come back.
        guard !hasCurrent || displaced != nil else { return }
        let stored = UserDefaults.standard.data(forKey: SessionCapsRuntimeSupport.selectionKey)
        let found = try await Task.detached { () -> (choice: (SessionCapsSelection, String?, Bool)?, displacedStale: Bool) in
            let list = try SessionCapsHIDUtilTransport.keyboards()
            let boot = try SessionCapsRuntimeSupport.bootSessionUUID()
            let devices = list.keyboards.map(\.device)
            let stale = displaced.map { (try? SessionCapsSelection.decode($0, currentBoot: boot)) == nil } ?? false
            func named(_ selection: SessionCapsSelection) -> String? {
                list.keyboards.first { $0.device == selection.device }?.name
            }
            // The chosen keyboard back at the same port gets its choice back,
            // ahead of whatever automatic setup picked while it was away.
            if let rebound = SessionCapsRuntimeSupport.reboundSelection(selectionData: displaced, devices: devices, boot: boot)
                ?? SessionCapsRuntimeSupport.reboundSelection(selectionData: stored, devices: devices, boot: boot)
            {
                return ((rebound, named(rebound), true), stale)
            }
            if hasCurrent { return (nil, stale) }
            let selection = try SessionCapsRuntimeSupport.automaticSelection(devices: devices, withheld: list.withheld, boot: boot)
            return ((selection, named(selection), false), stale)
        }.value
        guard sessionStartIsCurrent(generation) else { throw CancellationError() }
        // A new boot ends any claim: a restart always asks again.
        if found.displacedStale { SessionCapsSelectionStore.shared.setDisplaced(nil, name: nil) }
        guard let (selection, name, rebound) = found.choice else { return }
        try SessionCapsSelectionStore.shared.save(selection)
        SessionCapsSelectionStore.shared.saveName(name)
        if rebound {
            AppLogger.shared.info("[Session] Caps keyboard reconnected at the same port; keeping its choice")
            if sessionCapsDisconnectedName != nil || displaced != nil {
                sessionCapsNotice = if let name {
                    String(localized: "\(name) was reconnected. Caps Lock rules are back on.")
                } else {
                    String(localized: "Your keyboard was reconnected. Caps Lock rules are back on.")
                }
            }
            sessionCapsDisconnectedName = nil
            SessionCapsSelectionStore.shared.setDisplaced(nil, name: nil)
        }
    }

    private func startSessionAdmitted(reason: String, generation: UInt64) async -> Bool {
        guard await prepareSessionStart(generation: generation) else { return false }
        return await launchPreparedSession(reason: reason, generation: generation)
    }

    private func launchPreparedSession(reason: String, generation: UInt64) async -> Bool {
        guard sessionStartIsCurrent(generation) else { return false }
        stopGraceUntil = nil
        isStartingKanata = true
        defer { isStartingKanata = false }
        #if DEBUG
            if let start = testSessionStart {
                let result = await start(reason)
                guard sessionStartIsCurrent(generation) else {
                    // The seam represents a launch that can complete after
                    // cancellation, just like NSWorkspace. Cleanup stays admitted.
                    _ = await stopSessionAdmitted(reason: "Superseded start")
                    return false
                }
                if result {
                    remappingOnSince = Date()
                    await invalidatePermissionsForNewSessionRuntime()
                }
                return result
            }
        #endif
        let started = await startSessionRuntime(reason: reason, generation: generation)
        if started { remappingOnSince = Date() }
        return started
    }

    func stopSessionAdmitted(reason: String) async -> Bool {
        AppLogger.shared.log("Stopping session runtime (\(reason))")
        intentionalStopDepth += 1
        defer {
            intentionalStopDepth = max(0, intentionalStopDepth - 1)
            if intentionalStopDepth == 0 {
                stopGraceUntil = Date().addingTimeInterval(intentionalStopGrace)
            }
        }
        #if DEBUG
            if let stop = testSessionStop { return await stop() }
        #endif
        return await stopSessionRuntime()
    }

    func isInTransientRuntimeStartupWindow() async -> Bool {
        // Session starts are owned and awaited here. Once the attempt returns,
        // no service is starting in the background. A creation/attempt-age grace
        // would hide Start after a completed permission refusal.
        isBringingRemappingOn
    }

    /// Remapping is off for now and KeyPath is turning it on, whatever has to happen first: stopping the
    /// old worker, putting Caps Lock back, or waiting. The one answer for every screen, so that no step
    /// of a restart looks like remapping that stopped.
    var isBringingRemappingOn: Bool {
        if isRecoveringFromSystemWake { return true }
        // Stop ends this at once, though the step it interrupts may take a while to return. So does a
        // cleanup that keeps failing: it goes on trying, but may never succeed.
        // And so does a refusal: KeyPath may try again later, but the person has to act first.
        guard sessionWantsRunning, knownStartRefusal == nil else { return false }
        return isStartingKanata || bringingOn == sessionIntentGeneration
            || (sessionCleanupTask != nil && !sessionCleanupIsLate) || workerEndIsUnseen
    }

    /// The worker just ended, and the supervisor, which looks four times a second, is about to find out.
    private var workerEndIsUnseen: Bool {
        sessionSupervisionTask != nil && sessionApplication?.isTerminated == true && sessionNonce != sessionEndSeen
    }

    func whileBringingOn<Result>(_ generation: UInt64, _ work: () async -> Result) async -> Result {
        let outer = bringingOn
        bringingOn = generation
        // One that began inside another leaves it in place, and never ends a newer one.
        defer { if bringingOn == generation { bringingOn = outer == generation ? outer : nil } }
        return await work()
    }

    /// A worker that is running and has the keyboard, by its own report.
    private var isRemappingOn: Bool {
        Self.isRunning(currentSessionReport())
    }

    /// A check made before this worker was on can't know about it. A later one that finds a fault is right.
    func cameOn(after check: Date) -> Bool {
        guard let remappingOnSince, check < remappingOnSince else { return false }
        return isRemappingOn
    }

    /// Remapping is on, or KeyPath is turning it on by itself, so setup has nothing to do.
    func isOnOrComingBack() async -> Bool {
        if isBringingRemappingOn { return true }
        guard sessionWantsRunning else { return false }
        if isRemappingOn { return true }
        // A late worker is stopped after this long, so an older mark says nothing about now.
        return sessionLateSince.map { .now - $0 < Self.lateSessionGrace * 2 } ?? false
    }

    // MARK: - Runtime Status

    func currentRuntimeStatus() async -> RuntimeStatus {
        if isStartingKanata, sessionWantsRunning { return .starting }
        guard let report = currentSessionReport() else {
            if let refusal = sessionRecoveryRefusal { return .failed(reason: refusal) }
            if let refusal = sessionConfigurationRefusal { return .failed(reason: refusal) }
            if let admission = sessionConfigurationAdmission,
               let reason = refusalMessage(admission)
            {
                return .failed(reason: reason)
            }
            return .stopped
        }
        return Self.isRunning(report)
            ? .running(pid: Int(report.pid)) : .failed(reason: report.failure ?? report.state.rawValue)
    }

    private static func isRunning(_ report: SessionRuntimeReport?) -> Bool {
        report?.state == .running && report?.tapActive == true
    }

    // MARK: - Validation Start

    func startKanataWithValidation() async {
        _ = await startKanata(reason: "Session validation start")
    }

    // MARK: - Permission Checks

    func shouldShowWizardForPermissions() async -> Bool {
        let snapshot = await SystemStateProvider.shared.refreshPermissionSnapshot()
        return snapshot.blockingIssue != nil
    }
}
