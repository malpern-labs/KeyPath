import AppKit
import Carbon
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

extension ServiceLifecycleCoordinator {
    func currentSessionReport() -> SessionRuntimeReport? {
        #if DEBUG
            if let report = testSessionCurrentReport { return report() }
        #endif
        guard let application = sessionApplication, !application.isTerminated,
              let nonce = sessionNonce, let report = sessionReportReader?.read(),
              report.isCurrent(nonce: nonce, pid: application.processIdentifier, uid: getuid(), now: Date())
        else {
            // One late report write must not cut every client off; clear the
            // path only when the worker itself is gone.
            if sessionApplication.map(\.isTerminated) ?? true { EngineControlEndpoint.publish(nil) }
            return nil
        }
        // Clients reach the engine only through the socket this worker reports (ADR-046).
        EngineControlEndpoint.publish(report.controlSocketPath)
        return report
    }

    /// The worker's own report while it shuts down in order. Bounded by
    /// `SessionRuntimeReport.finishingGrace`, so a worker stuck mid-shutdown
    /// is still stopped as unresponsive.
    func finishingSessionReport(nonce: String, pid: Int32) -> SessionRuntimeReport? {
        guard let report = sessionReportReader?.read(),
              report.isFinishing(nonce: nonce, pid: pid, uid: getuid(), now: Date())
        else { return nil }
        return report
    }

    var sessionManagedCapsActive: Bool {
        guard let report = currentSessionReport(), report.state == .running, report.tapActive,
              let generation = report.managedCapsGeneration else { return false }
        return generation == sessionNonce
    }

    func sessionRuntimeKeyAccess() async -> PermissionOracle.RuntimeKeyAccess? {
        if let report = currentSessionReport() { return Self.runtimeKeyAccess(report) }
        guard !startsSuppressed else { return nil }
        // Capability checks launch a separate copy of the app too. Serialize
        // them with stop so uninstall waits for existing probes before trashing
        // the bundle, and queued checks cannot launch during shutdown.
        let probedPermissions: PermissionOracle.RuntimeKeyAccess?
        do {
            probedPermissions = try await sessionOperationGate.withOperation { [self] _ in
                await probeSessionCapabilities()
            }
        } catch {
            return nil
        }
        // An owned runtime may finish starting while the independent probe is
        // suspended. Revalidate ownership/freshness before publishing the older
        // probe result (including a missing result) to the permission cache.
        if let report = currentSessionReport() { return Self.runtimeKeyAccess(report) }
        return probedPermissions
    }

    private func probeSessionCapabilities() async -> PermissionOracle.RuntimeKeyAccess? {
        guard !startsSuppressed, !Task.isCancelled else { return nil }
        #if DEBUG
            if let probe = testSessionCapabilityProbe { return await probe() }
        #endif
        do {
            let (application, url, nonce) = try await launchSessionProcess(capabilitiesOnly: true)
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let reader = SessionReportReader(url: url)
            let report = try await Self.awaitCapabilityReport(
                read: {
                    guard let report = reader.read(), report.state == .capabilities,
                          report.isCurrent(nonce: nonce, pid: application.processIdentifier, uid: getuid(), now: Date())
                    else { return nil }
                    return report
                },
                sleep: { try await Task.sleep(for: .milliseconds(50)) },
                abandon: {
                    // NSWorkspace may return an application without a valid PID (e.g. -1).
                    // Never let that become a process-group/broadcast signal target.
                    // Signal only the independently launched process owned by this call.
                    let probePID = application.processIdentifier
                    if probePID > 0, !application.isTerminated { kill(probePID, SIGTERM) }
                }
            )
            if let report { return Self.runtimeKeyAccess(report) }
        } catch {
            AppLogger.shared.warn("Session permission report unavailable")
        }
        return nil
    }

    /// The worker's argv. Uninstall's sweep recognizes workers by these flags,
    /// so a test pins them to SessionWorkerProcess.parse.
    nonisolated static func sessionLaunchArguments(
        capabilitiesOnly: Bool, reportPath: String, nonce: String, ownerPID: Int32,
        ownerPIDVersion: UInt32?, configPath: String
    ) -> [String] {
        // The PID version names this exact app process; the engine admits only it (ADR-046).
        let ownerVersion = ownerPIDVersion.map { ["--session-owner-pidversion", String($0)] } ?? []
        return [
            capabilitiesOnly ? "--session-capabilities" : "--session-runtime",
            "--session-report", reportPath, "--session-nonce", nonce,
            "--session-owner", String(ownerPID)
        ] + ownerVersion + [
            "--session-config", configPath
        ]
    }

    /// Polls about two seconds for the probe's report. A timeout, a cancelled
    /// wait, or a thrown error all abandon the probe, and every one of them
    /// signals it: on 2026-11-03 a cancelled wait skipped the signal and two
    /// probes outlived their app.
    static func awaitCapabilityReport(
        attempts: Int = 40, read: () -> SessionRuntimeReport?,
        sleep: () async throws -> Void, abandon: () -> Void
    ) async throws -> SessionRuntimeReport? {
        var reported = false
        defer { if !reported { abandon() } }
        for _ in 0 ..< attempts {
            if let report = read() {
                reported = true
                return report
            }
            try await sleep()
        }
        return nil
    }

    func startSessionRuntime(reason: String, generation: UInt64) async -> Bool {
        guard sessionStartIsCurrent(generation) else { return false }
        #if DEBUG
            if let readiness = testSessionRunningReadiness {
                if await readiness() { return adoptRunningSession(generation: generation) }
                guard await replaceSilentSession(generation: generation) else { return false }
            }
        #endif
        if let report = currentSessionReport(), report.state == .running, report.tapActive {
            let responding = await SystemStateProvider.shared.isEngineSocketResponding(path: report.controlSocketPath, timeoutMs: 300)
            if responding { return adoptRunningSession(generation: generation) }
            guard await replaceSilentSession(generation: generation) else { return false }
        }
        guard await stopSessionRuntime(), sessionStartIsCurrent(generation) else { return false }
        var didLaunch = false
        do {
            sessionLaunchWakeEpoch = sessionWakeEpoch
            let (application, url, nonce) = try await launchSessionProcess(capabilitiesOnly: false)
            sessionApplication = application
            sessionReportURL = url
            sessionNonce = nonce
            notedBursts = 0
            sessionOutputsRecovered = false
            didLaunch = true
            // NSWorkspace can finish a launch despite task cancellation. Retain
            // its ownership first, then clean it before releasing admission.
            guard sessionStartIsCurrent(generation) else {
                _ = await stopSessionRuntime()
                return false
            }
            // Startup includes writing the Caps Lock mapping to every keyboard
            // interface, several hidutil runs each. With a few keyboard-class
            // devices attached that takes longer than four seconds, and an
            // iteration count retired healthy workers mid-write. A worker that
            // fails or exits still ends this wait at once.
            let startupDeadline = ContinuousClock.now + Self.sessionStartupTimeout
            while ContinuousClock.now < startupDeadline {
                guard sessionStartIsCurrent(generation) else {
                    _ = await stopSessionRuntime()
                    return false
                }
                if let report = currentSessionReport() {
                    if report.state == .running, report.tapActive,
                       await SystemStateProvider.shared.isEngineSocketResponding(path: report.controlSocketPath, timeoutMs: 300)
                    {
                        guard sessionStartIsCurrent(generation) else {
                            _ = await stopSessionRuntime()
                            return false
                        }
                        await AppContextService.shared.start()
                        guard sessionStartIsCurrent(generation) else {
                            _ = await stopSessionRuntime()
                            return false
                        }
                        await invalidatePermissionsForNewSessionRuntime()
                        if Self.workerPausedCaps(intended: sessionCapsIntermediate != nil,
                                                 managedCapsGeneration: report.managedCapsGeneration, nonce: nonce)
                        {
                            // The keyboard went away between the choice and the
                            // worker's own check, so the worker runs paused.
                            if SessionCapsRuntimeSupport.selectedKeyboardOnly() {
                                sessionCapsIntermediate = nil
                            }
                            sessionCapsNotice = nil
                            sessionCapsPaused = SessionCapsRuntimeSupport.selectedKeyboardOnly()
                                ? Self.capsPausedMessage(
                                    disconnected: SessionCapsSelectionStore.shared.savedName ?? String(localized: "The keyboard chosen for Caps Lock"),
                                    setupOff: false
                                )
                                :
                                String(
                                    localized: "Caps Lock rules could not start on a connected keyboard. Your other rules keep working. Check keyboard details in Settings → Status → Caps Lock remapping."
                                )
                        }
                        if !SessionCapsRuntimeSupport.selectedKeyboardOnly(),
                           let coverage = report.capsCoverage,
                           let warning = Self.capsCoverageWarning(coverage)
                        {
                            sessionCapsPaused = warning
                        }
                        onError?(nil)
                        onWarning?(sessionCapsNotice ?? sessionCapsPaused)
                        sessionCapsNotice = nil
                        notifyStateChanged()
                        guard sessionStartIsCurrent(generation), sessionApplication === application,
                              sessionNonce == nonce else { return false }
                        // Also when it has just ended: only the supervisor restarts it or says why not.
                        superviseSessionRuntime(generation: generation)
                        guard sessionStartIsCurrent(generation), sessionApplication === application,
                              sessionNonce == nonce, !application.isTerminated else { return false }
                        IncidentHistory.record(.workerReady)
                        sessionConfigRaceRetry = nil
                        AppLogger.shared.log(
                            "Session runtime ready (\(reason)) parentPID=\(getpid()) workerPID=\(application.processIdentifier) nonce=\(nonce)"
                        )
                        return true
                    }
                    if report.state == .failed || report.state == .secureInput { break }
                }
                if application.isTerminated { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            await settleFailedStart(pid: application.processIdentifier, nonce: nonce, generation: generation, reason: reason) { [self] in
                await stopSessionRuntime()
            }
            return false
        } catch {
            if didLaunch { _ = await stopSessionRuntime() }
            if sessionStartIsCurrent(generation) { onError?(String(localized: "Remapping failed to launch: \(error.localizedDescription)")) }
        }
        notifyStateChanged()
        return false
    }

    /// The worker ended or never became ready. Read why first, because cleaning up deletes its report. Say so only if
    /// this start is still the one wanted.
    func settleFailedStart(
        pid: Int32, nonce: String, generation: UInt64, reason: String, cleanUp: () async -> Bool
    ) async {
        let terminalReport = sessionReportReader?.read()
        if let terminalReport, terminalReport.belongsTo(nonce: nonce, pid: pid, uid: getuid()) {
            recordTerminalIncident(terminalReport)
            AppLogger.shared
                .info("[SessionRuntime] Startup retired state=\(terminalReport.state.rawValue) reason=\(terminalReport.recoveryReason ?? "none") failure=\(terminalReport.failure ?? "none")")
        }
        #if KEYPATH_TAP_TIMEOUT_EXPERIMENT
            if let terminalReport,
               sessionStartIsCurrent(generation),
               sessionApplication?.processIdentifier == pid,
               sessionNonce == nonce,
               let diagnostic = terminalReport.experimentalTerminalStartupDiagnosticJSON(
                   parentPID: getpid(), expectedWorkerPID: pid,
                   expectedUID: getuid(), expectedNonce: nonce,
                   launchGeneration: generation, now: Date()
               )
            {
                // This is evidence only. The original failure and cleanup path
                // proceeds unchanged even when the diagnostic is absent.
                AppLogger.shared.error("SESSION_TERMINAL_STARTUP \(diagnostic)")
            }
        #endif
        let cleanedUp = await cleanUp()
        if reason == "System wake", sessionStartIsCurrent(generation),
           Self.canRetryWakeStartup(terminalReport, nonce: nonce, pid: pid,
                                    uid: getuid(), cleanedUp: cleanedUp)
        {
            sessionWakeRetryGeneration = generation
            onWarning?(String(localized: "Waiting for your keyboard to become ready."))
            notifyStateChanged()
            return
        }
        if scheduleInterruptedStartupRecovery(terminalReport, nonce: nonce,
                                              pid: pid,
                                              generation: generation, cleanedUp: cleanedUp) { return }
        let failure = terminalReport?.failure.map(Self.sessionFailureRecoveryMessage)
        if sessionStartIsCurrent(generation) { onError?(String(localized: "Remapping could not start: \(failure ?? "no current tap and TCP evidence")")) }
        notifyStateChanged()
    }

    /// A retained worker needs supervision even with stale or terminal health.
    /// The existing supervisor checks launch identity and owns cleanup/recovery.
    func retainOwnedSessionSupervision(generation: UInt64) {
        guard sessionStartIsCurrent(generation) else { return }
        superviseSessionRuntime(generation: generation)
    }

    /// Permission evidence sampled before this worker existed describes no
    /// runtime (startup) or the previous one (wake). Validation published from
    /// it would show a false setup issue right after a successful start.
    func invalidatePermissionsForNewSessionRuntime() async {
        await invalidatePermissionSnapshot()
    }

    /// Someone asked for remapping, so a worker that does not answer makes way for a new one.
    /// Stopping it and giving up turned remapping off for a person who had asked for it.
    private func replaceSilentSession(generation: UInt64) async -> Bool {
        guard sessionCleanupTask == nil, sessionTerminationGuard == nil else { return false }
        return await stopSessionAdmitted(reason: "Existing session did not respond") && sessionStartIsCurrent(generation)
    }

    private func adoptRunningSession(generation: UInt64) -> Bool {
        guard sessionStartIsCurrent(generation), sessionCleanupTask == nil,
              sessionTerminationGuard == nil else { return false }
        // Public starts change intent even when the same process remains live.
        // Transfer supervision to that intent instead of abandoning the worker.
        superviseSessionRuntime(generation: generation)
        return true
    }

    /// Called only under lifecycle admission. Cancellation never skips cleanup.
    func stopSessionRuntime() async -> Bool {
        let application = sessionApplication
        let reportURL = sessionReportURL
        let nonce = sessionNonce
        sessionSupervisionTask?.cancel()
        sessionSupervisionTask = nil
        await AppContextService.shared.stop()
        if let application, !application.isTerminated {
            let exited = sessionTerminationGuard == nil ? await Self.awaitGracefulSessionExit(
                isTerminated: { application.isTerminated },
                sendTermination: { _ = Self.signalSessionProcess(pid: application.processIdentifier, signal: SIGTERM) },
                wait: { await self.waitForSessionTermination() }
            ) : false
            if !exited {
                await terminateIdleSessionWorker(application, nonce: nonce)
            }
            guard application.isTerminated else {
                scheduleSessionCleanup(application, nonce: nonce)
                onError?(String(localized: "Keyboard cleanup is still finishing. Wait a moment and try again."))
                return false
            }
        }
        // Never clear a different launch's fields or delete its durable ledger.
        guard sessionApplication === application, sessionNonce == nonce,
              sessionReportURL == reportURL else { return false }
        // The worker is dead: release exclusion before normal journal recovery.
        sessionTerminationGuard?.release()
        sessionTerminationGuard = nil
        if let application { _ = recoverSessionOutputs(for: application) }
        guard await restoreSessionCaps(for: application) else {
            if let application { scheduleSessionCleanup(application, nonce: nonce) }
            return false
        }
        if let reportURL {
            try? FileManager.default.removeItem(at: reportURL.deletingLastPathComponent())
        }
        sessionCleanupTask?.cancel()
        sessionCleanupTask = nil
        sessionApplication = nil
        sessionReportURL = nil
        sessionNonce = nil
        sessionOutputsRecovered = false
        notifyStateChanged()
        return true
    }

    /// Exclusion is held until the exact worker is observed dead, not merely
    /// until kill returns. A marker or foreign owner always refuses escalation.
    private func terminateIdleSessionWorker(_ application: NSRunningApplication, nonce: String?) async {
        guard let nonce, sessionApplication === application, sessionNonce == nonce else { return }
        if sessionTerminationGuard == nil {
            let pid = application.processIdentifier, uid = getuid(), parentPID = getpid()
            let directory = SessionCapsRuntimeSupport.journalDirectory()
            do {
                sessionTerminationGuard = try await Task.detached {
                    let owner = try SessionCapsMappingPolicy.Owner(
                        uid: uid, parentPID: parentPID, workerPID: pid, nonce: nonce,
                        generation: nonce, bootSessionUUID: SessionCapsRuntimeSupport.bootSessionUUID()
                    )
                    return try SessionCapsMappingLease(directory: directory, backend: SessionCapsHIDUtilTransport.backend())
                        .acquireTerminationGuard(expectedOwner: owner)
                }.value
            } catch { return }
        }
        guard !application.isTerminated else { return }
        _ = Self.signalSessionProcess(pid: application.processIdentifier, signal: SIGKILL)
        for _ in 0 ..< 40 {
            if application.isTerminated { return }
            await waitForSessionTermination()
        }
    }

    /// Cleanup survives Stop intent and caller cancellation. Stale cleanup cannot
    /// touch a subsequent launch. Once it is done, remapping comes back if it is still wanted.
    private func scheduleSessionCleanup(_ application: NSRunningApplication, nonce: String?) {
        guard sessionCleanupTask == nil, let nonce else { return }
        let pid = application.processIdentifier
        sessionCleanupIsLate = false
        sessionCleanupTask = Task.detached { [weak self] in
            // What cannot be put right soon may never be. Start, Stop and Quit wait while this tries.
            var delay = Duration.seconds(2)
            var tries = 0
            while !Task.isCancelled {
                await self?.waitForSessionCleanup(delay)
                guard !Task.isCancelled else { return }
                if await self?.sessionCleanupTick(nonce: nonce, pid: pid) != true { break }
                delay = min(delay * 2, .seconds(60))
                tries += 1
                if tries == 3 { await self?.sayCleanupIsLate() }
            }
            // Practice may have been waiting for this stop; nobody else would end its pause.
            await self?.endPracticePause()
        }
    }

    private func sayCleanupIsLate() {
        sessionCleanupIsLate = true
        notifyStateChanged()
    }

    private func waitForSessionCleanup(_ delay: Duration) async {
        #if DEBUG
            if let testSessionCleanupWait { return await testSessionCleanupWait(delay) }
        #endif
        try? await Task.sleep(for: delay)
    }

    /// For when nothing runs although it is wanted, and the task that would have started it is over:
    /// a worker that took too long to stop, or a practice that gave up. Runs on its own, because
    /// finishing a cleanup cancels the task that did it.
    func comeBackIfWanted(detail: String) {
        let generation = sessionIntentGeneration
        guard sessionNonce == nil, sessionApplication == nil, sessionWantsRunning else { return }
        sessionSupervisionTask = Task.detached { [weak self] in
            guard let self else { return }
            // A name of its own: the worker's loss may have been handled already, by a start that failed.
            if await comeBack(nonce: UUID().uuidString, cause: Self.lateSignal, detail: detail, generation: generation,
                              now: { .now }, waitUntil: { try await ContinuousClock().sleep(until: $0) }) { return }
            await sayRemappingStopped(generation: generation)
        }
    }

    private func sayRemappingStopped(generation: UInt64) {
        guard sessionStartIsCurrent(generation) else { return }
        onError?(String(localized: "Remapping stopped after its heartbeat was lost. Restart to recover."))
        notifyStateChanged()
    }

    private func sessionCleanupTick(nonce: String, pid: Int32) async -> Bool {
        await (try? sessionOperationGate.withOperation { @MainActor [self] _ in
            guard sessionNonce == nonce, let application = sessionApplication,
                  application.processIdentifier == pid else { return false }
            if !application.isTerminated { await terminateIdleSessionWorker(application, nonce: nonce) }
            guard application.isTerminated else { return true }
            return await !stopSessionRuntime()
        }) ?? true
    }

    /// One signal boundary for owned session shutdown; injected transport keeps
    /// lifecycle tests from signaling the host or its process group.
    @discardableResult
    static func signalSessionProcess(
        pid: Int32, signal: Int32,
        send: (Int32, Int32) -> Int32 = { kill($0, $1) }
    ) -> Bool {
        guard pid > 0 else { return false }
        return send(pid, signal) == 0
    }

    /// Thirty seconds covers bounded acquisition plus restoration. Escalation
    /// is separate and requires the retained mapping exclusion guard.
    static func awaitGracefulSessionExit(isTerminated: () -> Bool,
                                         sendTermination: () -> Void,
                                         wait: () async -> Void) async -> Bool
    {
        if isTerminated() { return true }
        sendTermination()
        for _ in 0 ..< 600 {
            if isTerminated() { return true }
            await wait()
        }
        return isTerminated()
    }

    private func waitForSessionTermination() async {
        // A cancelled start still owns its late launch. Give shutdown the same
        // bounded grace instead of cancelled sleeps racing straight to SIGKILL.
        await Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            return ()
        }.value
    }

    private func superviseSessionRuntime(generation: UInt64) {
        onRemappingStarted?()
        // Here, not at launch: a later start that keeps the same worker ends the earlier watch.
        watchForCapsReconnect(generation: generation)
        #if DEBUG
            if let observe = testSessionSupervisionStarted {
                observe(generation)
                return
            }
        #endif
        guard let application = sessionApplication, let nonce = sessionNonce else { return }
        let pid = application.processIdentifier
        sessionLateSince = nil
        sessionSupervisionTask?.cancel()
        // Do not inherit ConfigurationOperationGate's active TaskLocal permit.
        // Only scalar launch identity crosses this detached boundary. The weak
        // coordinator is promoted for one actor hop, not retained between polls.
        sessionSupervisionTask = Task.detached { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled,
                      await self?.superviseSessionTick(expectedNonce: nonce, pid: pid, generation: generation) == true else { return }
            }
        }
    }

    private func recordBursts(_ report: SessionRuntimeReport) {
        let total = report.largeOutputBursts ?? 0
        guard total > notedBursts else { return }
        IncidentHistory.record(.largeBurst, count: total - notedBursts)
        notedBursts = total
    }

    private func recordTerminalIncident(_ report: SessionRuntimeReport?) {
        guard let report else {
            IncidentHistory.record(.workerExited)
            return
        }
        recordBursts(report)
        switch report.state {
        case .secureInput: IncidentHistory.record(.secureInput, app: SecureInputApp.current()?.bundleID)
        case .failed:
            IncidentHistory.record(RuntimeIncident.failure(report.retirementReason ?? report.failure, eraseBacklog: report.eraseBacklog == true),
                                   count: report.queuedErases)
        case .running, .starting: IncidentHistory.record(.workerExited)
        case .stopped, .capabilities: break
        }
    }

    /// All process/report ownership and recovery remain on the main actor.
    /// Returns true only when this exact launch still needs another poll.
    func superviseSessionTick(expectedNonce: String, pid: Int32, generation: UInt64) async -> Bool {
        guard sessionStartIsCurrent(generation), sessionNonce == expectedNonce,
              let application = sessionApplication, application.processIdentifier == pid else { return false }
        if !application.isTerminated {
            guard let report = currentSessionReport() else {
                publishRuntimeValidationState(report: nil)
                // A worker in its orderly shutdown has stopped its heartbeat on
                // purpose. Wait for its exit so the terminal report, and any
                // restart it asks for, are handled below.
                if finishingSessionReport(nonce: expectedNonce, pid: pid) != nil { return true }
                return await handleLateSession(nonce: expectedNonce, generation: generation)
            }
            sessionLateSince = nil
            recordBursts(report)
            publishRuntimeValidationState(report: report)
            if !SessionCapsRuntimeSupport.selectedKeyboardOnly(),
               sessionCapsIntermediate != nil
            {
                let coverageWarning = report.capsCoverage.flatMap(Self.capsCoverageWarning)
                let warning = report.managedCapsGeneration == expectedNonce ? coverageWarning
                    : (coverageWarning ?? sessionCapsPaused
                        ?? String(localized: "Caps Lock rules are waiting for a compatible keyboard. Your other rules keep working."))
                if warning != sessionCapsPaused {
                    sessionCapsPaused = warning
                    onWarning?(warning)
                    notifyStateChanged()
                }
            }
            return true
        }
        await whileBringingOn(generation) {
            sessionEndSeen = expectedNonce
            await replaceEndedSession(application, expectedNonce: expectedNonce, generation: generation)
        }
        return false
    }

    /// The worker ended by itself: put back what it held, then bring remapping back or say why not.
    private func replaceEndedSession(_ application: NSRunningApplication, expectedNonce: String, generation: UInt64) async {
        publishRuntimeValidationState(report: nil)
        let terminalReport = recoverSessionOutputs(for: application)
        recordTerminalIncident(terminalReport)
        let restored = await (try? sessionOperationGate.withOperation { @MainActor [self] _ in
            guard sessionStartIsCurrent(generation), sessionApplication === application,
                  sessionNonce == expectedNonce else { return false }
            return await restoreSessionCaps(for: application)
        }) ?? false
        guard sessionStartIsCurrent(generation), sessionApplication === application,
              sessionNonce == expectedNonce else { return }
        guard restored else {
            // Nothing may start until this is put right. Keep trying, then come back.
            scheduleSessionCleanup(application, nonce: expectedNonce)
            return
        }
        if terminalReport?.state == .secureInput {
            let recoveryID = UUID()
            sessionWakeRecoveryRevision &+= 1
            sessionWakeRecovery = (generation, recoveryID)
            publishRuntimeValidationState(report: nil)
            defer {
                setSecureInputPause(false, recovery: recoveryID)
                if sessionWakeRecovery?.id == recoveryID {
                    sessionWakeRecovery = nil
                    sessionWakeRecoveryRevision &+= 1
                    notifyStateChanged()
                }
            }
            setSecureInputPause(true, recovery: recoveryID)
            onWarning?(String(localized: "Remapping is paused during secure typing."))
            while IsSecureEventInputEnabled() {
                guard sessionStartIsCurrent(generation), sessionApplication === application,
                      sessionNonce == expectedNonce else { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard sessionStartIsCurrent(generation), sessionApplication === application,
                  sessionNonce == expectedNonce else { return }
            // The same lifecycle owner resumes only after Secure Input ends.
            // Other failures require explicit recovery.
            _ = await resumeSessionRuntime(expectedGeneration: generation)
            return
        }
        if let failure = terminalReport?.recoveryReason,
           Self.isRecoverableSessionBoundary(failure)
        {
            _ = await resumeAfterSystemWake(expectedGeneration: generation,
                                            launchWakeEpoch: sessionLaunchWakeEpoch,
                                            wakeAlreadyObserved: failure != "system-will-sleep",
                                            retiredAt: terminalReport?.timestamp)
            return
        }
        if let report = terminalReport, report.state == .failed,
           let cause = report.failure, TapRecoveryBudget.handles(cause)
        {
            if await handleCaptureLoss(report: report, cause: cause, generation: generation) { return }
        }
        if Self.diedWithoutAReason(terminalReport),
           await comeBack(nonce: expectedNonce, cause: Self.crashed, detail: "state=\(terminalReport?.state.rawValue ?? "none")",
                          generation: generation, now: { .now },
                          waitUntil: { try await ContinuousClock().sleep(until: $0) }) { return }
        if let restart = Self.capsRestart(after: terminalReport?.failure) {
            if restart == .keyboardDisconnected {
                // The leased instance is gone and took its mapping with it; the
                // restore above retired the record. Keep every other rule running.
                sessionCapsDisconnectedName = SessionCapsSelectionStore.shared.savedName ?? String(localized: "The keyboard chosen for Caps Lock")
                // Kept so the same keyboard at the same port gets the choice back.
                SessionCapsSelectionStore.shared.setDisplaced(UserDefaults.standard.data(forKey: SessionCapsRuntimeSupport.selectionKey),
                                                              name: SessionCapsSelectionStore.shared.savedName)
            }
            AppLogger.shared.info("[SessionRuntime] Restarting session: \(restart.rawValue)")
            _ = await resumeSessionRuntime(expectedGeneration: generation, reason: restart.rawValue, retry: .otherRetry)
            return
        }
        if let terminalReport {
            AppLogger.shared
                .warnUnlessQuietTest(
                    "[SessionRuntime] Session ended: state=\(terminalReport.state) failure=\(terminalReport.failure ?? "none") retirementReason=\(terminalReport.retirementReason ?? "none") at=\(terminalReport.timestamp)"
                )
        } else {
            AppLogger.shared.warnUnlessQuietTest("[SessionRuntime] Session ended without a terminal report")
        }
        let recovery = terminalReport?.failure.map(Self.sessionFailureRecoveryMessage)
            ?? String(localized: "Quit and reopen KeyPath to recover.")
        onError?(String(localized: "Remapping stopped. Original keyboard input remains available. \(recovery)"))
        notifyStateChanged()
    }

    /// A worker that ends in order says so. One whose last word is that it was running, or that said nothing, crashed.
    static func diedWithoutAReason(_ report: SessionRuntimeReport?) -> Bool {
        guard let report else { return true }
        return report.state == .running || report.state == .starting
    }

    static func isRecoverableSessionBoundary(_ reason: String) -> Bool {
        ["system-will-sleep", "system-wake-observed", "session-resigned-active",
         "console-session-change-observed", "console-session-inactive"].contains(reason)
    }

    /// Startup failures that mean the configuration was saved while the worker
    /// was starting. A fresh start reads the new file.
    static func isStartupConfigurationRace(_ failure: String?) -> Bool {
        [SessionCapsRuntimeSupport.profileChangedReason,
         "managed-caps-config-changed-during-validation",
         "managed-caps-activation-refused: configIdentity"].contains(failure)
    }

    /// Bounded, so a profile that never settles still reaches the manual remedy.
    /// Reaching readiness clears the count.
    static let maximumConfigRaceRetries = 3

    private func claimConfigRaceRetry(_ report: SessionRuntimeReport, generation: UInt64) -> Bool {
        guard report.state == .failed, Self.isStartupConfigurationRace(report.failure) else { return false }
        let used = sessionConfigRaceRetry.flatMap { $0.generation == generation ? $0.count : nil } ?? 0
        guard used < Self.maximumConfigRaceRetries else { return false }
        sessionConfigRaceRetry = (generation, used + 1)
        AppLogger.shared.info("[SessionRuntime] Configuration changed during startup; retry \(used + 1) of \(Self.maximumConfigRaceRetries)")
        return true
    }

    /// Called only after startup cleanup, while admission is still held. The
    /// separate task waits until that admission is released before relaunching.
    @discardableResult
    func scheduleInterruptedStartupRecovery(_ report: SessionRuntimeReport?, nonce: String,
                                            pid: Int32, generation: UInt64, cleanedUp: Bool) -> Bool
    {
        guard cleanedUp, sessionStartIsCurrent(generation), let report,
              report.belongsTo(nonce: nonce, pid: pid, uid: getuid()),
              // Secure Input at launch (a locked screen or password field) is a
              // wait, not a setup failure; the loop resumes once it ends.
              report.state == .secureInput
              || (report.state == .stopped || report.state == .failed)
              && (Self.isRecoverableSessionBoundary(report.recoveryReason ?? "")
                  || Self.canRetryWakeStartup(report, nonce: nonce, pid: pid, uid: getuid(), cleanedUp: cleanedUp)
                  || claimConfigRaceRetry(report, generation: generation))
        else { return false }
        let reason = report.recoveryReason
        let epoch = sessionLaunchWakeEpoch
        sessionSupervisionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await resumeAfterSystemWake(expectedGeneration: generation, launchWakeEpoch: epoch,
                                            wakeAlreadyObserved: reason != "system-will-sleep",
                                            retiredAt: report.timestamp, retry: report.state == .secureInput ? .secureInputRetry : .wakeRetry)
        }
        return true
    }

    /// True when a newer intent or admission owns the result. False means the
    /// supervisor should publish the original capture failure and manual remedy.
    func handleCaptureLoss(
        report: SessionRuntimeReport, cause: String, generation: UInt64,
        now: () -> ContinuousClock.Instant = { .now },
        waitUntil: (ContinuousClock.Instant) async throws -> Void = { try await ContinuousClock().sleep(until: $0) }
    ) async -> Bool {
        let detail = "pid=\(report.pid) at=\(report.timestamp) startupAccess=\(report.effectiveInputAccess) startupAccessibility=\(report.accessibility) inputs=\(report.inputCount) outputs=\(report.outputCount) heldCount=\(report.heldOutputUsages.count)"
        return await comeBack(nonce: report.nonce, cause: cause, detail: detail, generation: generation,
                              now: now, waitUntil: waitUntil)
    }

    /// The one way remapping comes back by itself after a worker is lost, whatever the cause:
    /// one limit on restarts, one wait between them, and always either a restart or a message.
    private func comeBack(
        nonce: String, cause: String, detail: String, generation: UInt64,
        now: () -> ContinuousClock.Instant,
        waitUntil: (ContinuousClock.Instant) async throws -> Void
    ) async -> Bool {
        guard sessionStartIsCurrent(generation) else { return true }
        // A configuration refusal can reattach supervision to the retired worker.
        // Its terminal report must not replace the refusal or launch a second probe.
        guard tapRecoveryBudget.handledNonce != nonce else { return true }
        return await whileBringingOn(generation) {
            await comeBackNow(nonce: nonce, cause: cause, detail: detail, generation: generation, now: now, waitUntil: waitUntil)
        }
    }

    private func comeBackNow(
        nonce: String, cause: String, detail: String, generation: UInt64,
        now: () -> ContinuousClock.Instant,
        waitUntil: (ContinuousClock.Instant) async throws -> Void
    ) async -> Bool {
        let application = sessionApplication
        let expectedNonce = sessionNonce
        /// The terminal report only knows startup grants. Probe a fresh process.
        func stillOwnsLoss() -> Bool {
            sessionStartIsCurrent(generation) && sessionApplication === application
                && sessionNonce == expectedNonce && tapRecoveryBudget.handledNonce != nonce
        }
        var access = await sessionRuntimeKeyAccess()
        guard stillOwnsLoss() else { return true }
        var decision = tapRecoveryBudget.decision(now: now(), access: Self.accessForRestart(access?.status, cause: cause))
        // Keep the wait in the existing supervisor so Stop or a new launch cancels it.
        // Never hold admission while sleeping or reuse the old access probe on wake.
        if decision == .cooldown, let deadline = tapRecoveryBudget.nextAttempt {
            IncidentHistory.record(.cooldown)
            onWarning?(String(localized: "Remapping paused. KeyPath will try again within a minute."))
            notifyStateChanged()
            do { try await waitUntil(deadline) }
            catch { return true }
            guard stillOwnsLoss() else { return true }
            access = await sessionRuntimeKeyAccess()
            guard stillOwnsLoss() else { return true }
            decision = tapRecoveryBudget.decision(now: now(), access: Self.accessForRestart(access?.status, cause: cause))
        }
        AppLogger.shared.warn(
            "[SessionRuntime] Worker lost cause=\(cause) \(detail) decision=\(decision)"
        )
        switch decision {
        case .missingAccess:
            IncidentHistory.record(.missingAccess)
            onError?(Self.sessionFailureRecoveryMessage("missing-current-process-permission"))
            notifyStateChanged()
            return true
        case .exhausted:
            IncidentHistory.record(.retryLimitReached)
            onError?(String(localized: "Remapping stopped after three restart attempts in ten minutes. Release your keys and turn remapping back on in Settings → Status."))
            notifyStateChanged()
            return true
        case .unavailable, .cooldown:
            IncidentHistory.record(decision == .cooldown ? .cooldown : .accessUnavailable)
            return false
        case .retry:
            let result = await resumeAfterCaptureLoss(cause: cause, generation: generation, nonce: nonce)
            if result == .superseded { IncidentHistory.record(.recoverySuperseded) }
            AppLogger.shared.info("[SessionRuntime] Restart after \(cause) result=\(result)")
            // Starting has already said why it failed, or is waiting to try again. Nothing of the lost
            // worker is left to tell a failed start from a refused one here.
            if cause == Self.lateSignal { return true }
            if result == .failed, sessionStartIsCurrent(generation), sessionApplication === application,
               sessionNonce == expectedNonce, sessionConfigurationAdmission.flatMap(refusalMessage) == nil,
               recoveryRefusalForStartup == nil
            {
                // No replacement and no admission refusal. Keep the capture remedy visible.
                return false
            }
            return true
        }
    }

    enum CaptureRestart { case superseded, resumed, failed }

    func resumeAfterCaptureLoss(cause: String, generation: UInt64, nonce: String, deadline: ContinuousClock.Instant = .now + .seconds(5)) async -> CaptureRestart {
        guard sessionStartIsCurrent(generation) else { return .superseded }
        let original = sessionApplication
        let originalNonce = sessionNonce
        // Wait for a clean boundary. Only the longer wait below ever lets go of a key.
        while let blocker = sessionWakeReadinessBlocker() {
            guard ContinuousClock.now < deadline else {
                // A held key or a password field. Wait for as long as it takes, and say so.
                AppLogger.shared.warn("[SessionRuntime] Capture restart waiting for \(blocker)")
                tapRecoveryBudget.recordAttempt(now: .now, nonce: nonce)
                if await resumeAfterSystemWake(expectedGeneration: generation, launchWakeEpoch: sessionWakeEpoch,
                                               wakeAlreadyObserved: true, retry: .captureRetry) { return .resumed }
                return sessionStartIsCurrent(generation) ? .failed : .superseded
            }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return .superseded }
            guard sessionStartIsCurrent(generation), sessionApplication === original, sessionNonce == originalNonce else { return .superseded }
        }
        sessionSupervisionTask = nil
        tapRecoveryBudget.recordAttempt(now: .now, nonce: nonce)
        return await resumeSessionRuntime(expectedGeneration: generation, reason: cause, retry: .captureRetry) ? .resumed : .failed
    }

    /// Retirement restores old output first. A wake starts through ordinary
    /// admission; it never reuses the retired worker or its event queues.
    func resumeAfterSystemWake(expectedGeneration: UInt64, launchWakeEpoch: UInt64,
                               wakeAlreadyObserved: Bool, retiredAt: Date? = nil, retry: RuntimeIncident.Kind = .wakeRetry) async -> Bool
    {
        guard sessionStartIsCurrent(expectedGeneration) else { return false }
        let recoveryID = UUID()
        sessionWakeRecoveryRevision &+= 1
        sessionWakeRecovery = (expectedGeneration, recoveryID)
        defer {
            setSecureInputPause(false, recovery: recoveryID)
            if sessionWakeRecovery?.id == recoveryID {
                sessionWakeRecovery = nil
                sessionWakeRecoveryRevision &+= 1
                notifyStateChanged()
            }
        }
        // This supervisor now owns recovery rather than the retired worker.
        // Starting/cleaning a replacement must not cancel the task running this loop.
        // Stop, Quit and newer starts still invalidate its intent generation.
        sessionSupervisionTask = nil
        onWarning?(String(localized: "Remapping will resume when your keyboard session is ready."))
        notifyStateChanged()
        let recoveryStarted = Date()
        var lastBlocker: String?
        var heldSince: Date?
        var namedHeldKeys: [CGKeyCode]?
        var releasedHeldKeys: [CGKeyCode] = []
        while sessionStartIsCurrent(expectedGeneration) {
            // Screen wake can precede system wake by tens of seconds after a
            // quick lid close/open. Only a signal after this retirement counts;
            // an earlier display wake during the old worker's life must not.
            let signalled = wakeAlreadyObserved || (retiredAt.map { retirement in
                sessionLastWakeSignalAt.map { $0 >= retirement } ?? false
            } ?? (sessionWakeEpoch != launchWakeEpoch))
            let blocker = signalled ? sessionWakeReadinessBlocker() : "wake-notification"
            setSecureInputPause(blocker == "secure-input", recovery: recoveryID)
            if blocker != lastBlocker {
                AppLogger.shared.info("[SessionRuntime] Wake recovery gate: \(blocker ?? "ready") elapsedMs=\(Int(Date().timeIntervalSince(recoveryStarted) * 1000))")
                lastBlocker = blocker
            }
            // A key nobody is pressing can read as held indefinitely (a posted
            // press whose release never came). Past a normal keystroke, name it.
            if blocker == "held-keys" {
                let since = heldSince ?? Date()
                heldSince = since
                let held = SessionCapsRuntimeSupport.heldKeys()
                if Date().timeIntervalSince(since) >= 5, !held.isEmpty, held != namedHeldKeys {
                    namedHeldKeys = held
                    AppLogger.shared.warn("[SessionRuntime] Wake recovery waiting on \(held.count) held keys")
                    AppLogger.shared.pressedKey("[SessionRuntime] Held key codes \(held)")
                    onWarning?(Self.heldKeysWarning(held))
                }
                let release = Self.phantomHeldKeysToRelease(
                    held: held, heldFor: Date().timeIntervalSince(since), alreadyReleased: releasedHeldKeys
                )
                if !release.isEmpty {
                    releasedHeldKeys += release
                    AppLogger.shared.pressedKey("[SessionRuntime] Releasing key codes \(release)")
                    AppLogger.shared.warn("[SessionRuntime] Releasing \(release.count) keys held for \(Int(Self.phantomHeldKeyRelease))s")
                    SessionCapsRuntimeSupport.postHIDRelease(release)
                }
            } else {
                heldSince = nil
                namedHeldKeys = nil
            }
            if blocker == nil {
                AppLogger.shared.info("[SessionRuntime] Resuming after keyboard readiness")
                sessionWakeRetryGeneration = nil
                if await resumeSessionRuntime(expectedGeneration: expectedGeneration, reason: "System wake", retry: retry) { return true }
                guard sessionStartIsCurrent(expectedGeneration),
                      sessionWakeRetryGeneration == expectedGeneration else { return false }
                AppLogger.shared.info("[SessionRuntime] Wake startup interrupted; retrying after readiness checks")
            }
            #if DEBUG
                if let wait = testSessionWakeWait {
                    await wait()
                    continue
                }
            #endif
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return false }
        }
        return false
    }

    /// How long a key may read as held before recovery releases it itself.
    static let phantomHeldKeyRelease: TimeInterval = 15

    /// HID state can keep a key down after its release report was lost: the
    /// mini read A as held for minutes on 2026-11-08 with nothing pressed, and
    /// remapping never resumed until a key-up was posted for it. A real hold
    /// ends long before this, so release keys still held past the limit, once
    /// each. The release is a key-up, so a key that truly is still held only
    /// sees an early release.
    static func phantomHeldKeysToRelease(
        held: [CGKeyCode], heldFor: TimeInterval, alreadyReleased: [CGKeyCode]
    ) -> [CGKeyCode] {
        guard heldFor >= phantomHeldKeyRelease else { return [] }
        return held.filter { !alreadyReleased.contains($0) }
    }

    static func heldKeysWarning(_ keys: [CGKeyCode]) -> String {
        let names = keys.map { "\u{201C}\(KanataKeyCodeMap.overlayName(for: $0))\u{201D}" }
        if names.count == 1 {
            return String(localized: "Remapping is waiting because macOS reports the \(names[0]) key as held down. Press and release it to resume.")
        }
        return String(localized: "Remapping is waiting because macOS reports these keys as held down: \(names.joined(separator: ", ")). Press and release each one to resume.")
    }

    static func canRetryWakeStartup(_ report: SessionRuntimeReport?, nonce: String,
                                    pid: Int32, uid: UInt32, cleanedUp: Bool) -> Bool
    {
        guard cleanedUp, let report, report.belongsTo(nonce: nonce, pid: pid, uid: uid) else { return false }
        // A late system-wake notification can retire the replacement before
        // startup has installed its supervisor. Preserve the same recovery loop
        // after verified cleanup, just as for a held-key activation race.
        if report.state == .stopped || report.state == .failed,
           report.recoveryReason == "system-wake-observed" { return true }
        return report.state == .failed
            && report.failure == "managed-caps-activation-refused: physicalKeysHeld"
    }

    private func sessionWakeReadinessBlocker() -> String? {
        #if DEBUG
            if let blocker = testSessionWakeBlocker { return blocker() }
            if let ready = testSessionWakeReady { return ready() ? nil : "test-not-ready" }
        #endif
        guard !IsSecureEventInputEnabled() else { return "secure-input" }
        guard let console = SessionRuntimeEnvironmentObserver.currentConsole(),
              console.uid == getuid(), console.onConsole, console.loginDone else { return "console-not-ready" }
        do { try SessionCapsRuntimeSupport.requirePhysicalAllUp(); return nil }
        catch { return "held-keys" }
    }

    /// Disabled taps can indicate revoked consent, but the notification does not
    /// prove that cause. Offer permission recovery without reporting a false denial.
    static func sessionFailureRecoveryMessage(_ failure: String) -> String {
        AppLogger.shared.error("[SessionRuntime] Terminal failure: \(failure)")
        switch failure {
        case "missing-current-process-permission":
            return String(localized: "Enable \(AccessibilityPermissionPresentation.current.name) for KeyPath in System Settings, then quit and reopen KeyPath.")
        case "tap-disabled-observed":
            return String(localized: "Keyboard capture became inactive. Turn remapping back on in KeyPath. If it stops again, check Diagnostics.")
        case "tap-disabled-by-user-input", "modifying-tap-unavailable", "modifying-tap-not-enabled":
            return String(localized: "Check \(AccessibilityPermissionPresentation.current.name) for KeyPath in System Settings. If access is disabled, enable it, then quit and reopen KeyPath.")
        case "managed-caps-activation-refused: capsAlreadyMapped":
            let conflict = (try? SessionCapsRuntimeSupport.selectedDevice())
                .flatMap { try? SessionCapsRuntimeSupport.capsConflict(on: $0) }
            return (conflict ?? SessionCapsConflict(destination: 0)).message
        case "managed-caps-activation-refused: intermediateCollision":
            return String(localized: "Another app started using KeyPath\u{2019}s Caps Lock key. Quit and reopen KeyPath so it can choose another key.")
        case SessionCapsRuntimeSupport.keyboardDisconnectedReason:
            return String(localized: "The keyboard chosen for Caps Lock was disconnected. Choose a keyboard again in Settings → Status → Caps Lock remapping.")
        case SessionCapsRuntimeSupport.ownershipLostReason:
            return String(
                localized: "KeyPath could no longer verify its Caps Lock mapping on the chosen keyboard, so it stopped and restored it. If another app changed Caps Lock, or a second identical keyboard is connected, fix that, then quit and reopen KeyPath."
            )
        case "tap-disabled-by-timeout":
            return String(localized: "macOS stopped keyboard capture because it timed out. Turn remapping back on in KeyPath.")
        default:
            return String(localized: "Quit and reopen KeyPath to recover.")
        }
    }

    static let lateSignal = "heartbeat-lost"
    static let crashed = "worker-crashed"
    /// How much longer than `SessionRuntimeReport.isCurrent` allows a worker may stay silent before
    /// it is stopped. A busy Mac can hold up the worker's report while remapping still works.
    static let lateSessionGrace: Duration = .seconds(4)

    /// Losing capture can mean access was taken away, so that restart waits for proof of access.
    /// A late signal or a crash says nothing about access, and the Mac may be too busy to answer: only a
    /// clear no stops that restart. Starting checks access again either way.
    static func accessForRestart(_ access: PermissionOracle.Status?, cause: String) -> PermissionOracle.Status? {
        guard cause == lateSignal || cause == crashed else { return access }
        if case .denied? = access { return access }
        return .granted
    }

    /// The worker is running but its report is late. Look again for a while, then stop it and come
    /// back. Returns true while the supervisor should keep looking.
    func handleLateSession(
        nonce: String, generation: UInt64,
        now: () -> ContinuousClock.Instant = { .now },
        waitUntil: (ContinuousClock.Instant) async throws -> Void = { try await ContinuousClock().sleep(until: $0) }
    ) async -> Bool {
        let since = sessionLateSince ?? now()
        sessionLateSince = since
        guard now() - since >= Self.lateSessionGrace else { return true }
        sessionLateSince = nil
        await whileBringingOn(generation) {
            await replaceLateSession(nonce: nonce, generation: generation, now: now, waitUntil: waitUntil)
        }
        return false
    }

    private func replaceLateSession(
        nonce: String, generation: UInt64, now: () -> ContinuousClock.Instant,
        waitUntil: (ContinuousClock.Instant) async throws -> Void
    ) async {
        // Stopping cancels the supervisor, which is the task running this. Take it out first, and
        // put it back for the wait before a restart, so Stop or a new launch still ends that wait.
        let supervisor = sessionSupervisionTask
        let stopped = await (try? sessionOperationGate.withOperation { @MainActor [self] _ in
            guard sessionStartIsCurrent(generation), sessionNonce == nonce else { return false }
            sessionSupervisionTask = nil
            IncidentHistory.record(.heartbeatLost)
            let stopped = await stopSessionRuntime()
            if sessionStartIsCurrent(generation), sessionNonce == nil { sessionSupervisionTask = supervisor }
            return stopped
        }) ?? false
        guard sessionStartIsCurrent(generation) else { return }
        if stopped, await comeBack(nonce: nonce, cause: Self.lateSignal, detail: "stopped", generation: generation,
                                   now: now, waitUntil: waitUntil) { return }
        sayRemappingStopped(generation: generation)
    }

    func restoreSessionCaps(for application: NSRunningApplication?) async -> Bool {
        let directory = SessionCapsRuntimeSupport.journalDirectory()
        let nonce = sessionNonce
        let pid = application?.processIdentifier
        let parentPID = getpid(), uid = getuid()
        // `hidutil` can be slow just after the Mac wakes. Only that is worth asking again.
        for attempt in 1 ... 3 {
            do {
                #if DEBUG
                    if let recover = testSessionCapsRecovery {
                        try await recover()
                    } else {
                        try await recoverSessionCapsOnDisk(directory: directory, nonce: nonce, pid: pid,
                                                           parentPID: parentPID, uid: uid)
                    }
                #else
                    try await recoverSessionCapsOnDisk(directory: directory, nonce: nonce, pid: pid,
                                                       parentPID: parentPID, uid: uid)
                #endif
                sessionRecoveryRefusal = nil
                return true
            } catch SessionCapsHIDUtilTransport.Refusal.timedOut where attempt < 3 {
                AppLogger.shared.warn("[SessionRuntime] Caps restore timed out; trying again")
            } catch {
                break
            }
        }
        let reason = String(localized: "KeyPath couldn’t put Caps Lock back to normal. Restart your Mac to fix it.")
        if sessionRecoveryRefusal != reason {
            sessionRecoveryRefusal = reason
            onError?(reason)
        }
        notifyStateChanged()
        return false
    }

    private func recoverSessionCapsOnDisk(directory: URL, nonce: String?, pid: Int32?,
                                          parentPID: Int32, uid: UInt32) async throws
    {
        try await Task.detached {
            let owner: SessionCapsMappingPolicy.Owner? = if let nonce, let pid {
                try .init(uid: uid, parentPID: parentPID, workerPID: pid, nonce: nonce,
                          generation: nonce, bootSessionUUID: SessionCapsRuntimeSupport.bootSessionUUID())
            } else { nil }
            try SessionCapsRuntimeSupport.recoverPending(directory: directory, expectedOwner: owner)
        }.value
    }

    private func recoverSessionOutputs(for application: NSRunningApplication) -> SessionRuntimeReport? {
        guard application.isTerminated, let nonce = sessionNonce,
              let report = sessionReportReader?.read(),
              report.belongsTo(nonce: nonce, pid: application.processIdentifier, uid: getuid())
        else { return nil }
        if !sessionOutputsRecovered {
            releaseReportedOutputs(report)
            sessionOutputsRecovered = true
        }
        return report
    }

    private func releaseReportedOutputs(_ report: SessionRuntimeReport) {
        var state = SessionOutputState()
        for usage in report.heldOutputUsages {
            _ = try? state.translate(.init(value: 1, usagePage: 7, usage: usage))
        }
        for output in state.releaseAll() {
            guard let source = CGEventSource(stateID: .privateState),
                  let event = CGEvent(keyboardEventSource: source, virtualKey: output.keyCode, keyDown: false) else { continue }
            event.flags = CGEventFlags(rawValue: output.flags)
            event.setIntegerValueField(.eventSourceUserData, value: 0x4B50_5345_5353_494F)
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// How long macOS has to start a worker. Start, Stop and Quit all wait for this answer. A busy Mac takes a few seconds.
    static let launchLimit: Duration = .seconds(30)

    struct NoAnswer: LocalizedError {
        var errorDescription: String? {
            String(localized: "macOS did not start KeyPath’s keyboard engine in time. Turn remapping on again, or restart your Mac.")
        }
    }

    /// The answer, or `NoAnswer` once the time is up, however long `ask` goes on. An answer that comes after
    /// that goes to `tooLate`, so that what it brought is never left without an owner.
    static func answer<Answer: Sendable>(
        within limit: Duration, of ask: @escaping @MainActor () async throws -> Answer,
        tooLate: @escaping @MainActor (Answer) -> Void,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> Answer {
        try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<Answer, Error>? = continuation
            // Tasks of their own: a cancelled start still has to learn what it launched.
            let timer = Task { @MainActor in
                guard await (try? sleep(limit)) != nil else { return }
                waiting?.resume(throwing: NoAnswer())
                waiting = nil
            }
            Task { @MainActor in
                let result: Result<Answer, Error>
                do { result = try await .success(ask()) } catch { result = .failure(error) }
                timer.cancel()
                if let asked = waiting {
                    waiting = nil
                    asked.resume(with: result)
                } else if case let .success(late) = result { tooLate(late) }
            }
        }
    }

    private func launchSessionProcess(capabilitiesOnly: Bool) async throws -> (NSRunningApplication, URL, String) {
        guard !TestEnvironment.isRunningTests else {
            throw KeyPathError.process(.startFailed(reason: "Session application launches are disabled in unit tests"))
        }
        let nonce = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypath-session-\(nonce)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("report.json")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        configuration.arguments = Self.sessionLaunchArguments(
            capabilitiesOnly: capabilitiesOnly, reportPath: url.path, nonce: nonce, ownerPID: getpid(),
            ownerPIDVersion: EngineControlSocket.currentPIDVersion(),
            configPath: KeyPathConstants.Config.mainConfigPath
        )
        if !capabilitiesOnly {
            sessionCapsIntermediate = nil
            sessionCapsPaused = nil
            // Always say explicitly; the worker must not fall back to a saved
            // selection this launch declined.
            var passed = SessionCapsRuntimeSupport.noSelection
            if !SessionCapsRuntimeSupport.selectedKeyboardOnly(),
               let usage = await chooseAllCapsIntermediate()
            {
                passed = SessionCapsRuntimeSupport.allKeyboardLaunchValue(intermediateUsage: usage)
                sessionCapsIntermediate = usage
            } else if SessionCapsRuntimeSupport.selectedKeyboardOnly(),
                      let selection = try await chooseCapsSelection()
            {
                passed = try String(decoding: JSONEncoder().encode(selection), as: UTF8.self)
                sessionCapsIntermediate = selection.intermediateUsage
            }
            configuration.environment = [SessionCapsRuntimeSupport.selectionEnvironmentKey: passed]
        }
        AppLogger.shared.log(
            "Session application launch requested parentPID=\(getpid()) nonce=\(nonce) capabilitiesOnly=\(capabilitiesOnly)"
        )
        do {
            let application = try await Self.answer(within: Self.launchLimit, of: {
                try await NSWorkspace.shared.openApplication(
                    at: URL(fileURLWithPath: Bundle.main.bundlePath), configuration: configuration
                )
            }, tooLate: { late in
                // Nobody owns this one: another start may have its own worker by now.
                AppLogger.shared.warn("Session application launch answered too late; stopping workerPID=\(late.processIdentifier) nonce=\(nonce)")
                Self.signalSessionProcess(pid: late.processIdentifier, signal: SIGTERM)
            })
            AppLogger.shared.log(
                "Session application launch returned parentPID=\(getpid()) workerPID=\(application.processIdentifier) nonce=\(nonce) capabilitiesOnly=\(capabilitiesOnly)"
            )
            return (application, url, nonce)
        } catch {
            let launchError = error as NSError
            let redactedPaths = [directory.path, KeyPathConstants.Config.mainConfigPath,
                                 Bundle.main.bundlePath, NSHomeDirectory()]
            let description = redactedPaths.reduce(launchError.localizedDescription) {
                $0.replacingOccurrences(of: $1, with: "[redacted-path]")
            }.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            AppLogger.shared.log(
                "Session application launch failed parentPID=\(getpid()) nonce=\(nonce) capabilitiesOnly=\(capabilitiesOnly) domain=\(launchError.domain.prefix(128)) code=\(launchError.code) description=\(description.prefix(256))"
            )
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Re-checks the intermediate at every session start: a key another app
    /// mapped, a keyboard shortcut, or a new rule since the last start moves
    /// the reservation to the next free key, saved so Settings shows it.
    /// nil when the profile does not need managed Caps.
    private func chooseAllCapsIntermediate() async -> UInt32? {
        let path = KeyPathConstants.Config.mainConfigPath
        guard !UserDefaults.standard.bool(forKey: SessionCapsRuntimeSupport.automaticSetupDisabledKey) else {
            let admission = SessionCapsRuntimeSupport.admit(configPath: path, runtimeHost: .current())
            if admission.capsPaused {
                sessionCapsPaused = Self.capsPausedMessage(disconnected: nil, setupOff: true)
            }
            return nil
        }
        let occupied: Set<UInt32>
        do {
            occupied = try await Task.detached { try SessionCapsRuntimeSupport.occupiedIntermediates() }.value
        } catch {
            AppLogger.shared.warn("[SessionRuntime] Could not read keyboard mappings for the Caps intermediate: \(error)")
            occupied = []
        }
        let admission = SessionCapsRuntimeSupport.admit(configPath: path, runtimeHost: .current(),
                                                        requireSelection: false, occupied: occupied)
        onAdmissionEnvironment?(.init(intermediateUsage: admission.managedCaps ? admission.intermediateUsage : nil,
                                      occupied: occupied, foreignCapsOwner: nil))
        guard admission.managedCaps else {
            if case let .invalid(reason) = admission.result {
                sessionCapsPaused = String(localized: "Caps Lock rules are off: \(reason). Your other rules keep working.")
            }
            return nil
        }
        UserDefaults.standard.set(admission.intermediateUsage, forKey: SessionCapsRuntimeSupport.allIntermediateKey)
        return admission.intermediateUsage
    }

    /// The advanced single-keyboard path retains exact-device consent and
    /// rechecks its intermediate before each worker launch.
    private func chooseCapsSelection() async throws -> SessionCapsSelection? {
        let path = KeyPathConstants.Config.mainConfigPath
        let needed = SessionCapsRuntimeSupport.admit(configPath: path, runtimeHost: .current())
        if needed.capsPaused {
            sessionCapsPaused = Self.capsPausedMessage(
                disconnected: sessionCapsDisconnectedName,
                setupOff: UserDefaults.standard.bool(forKey: SessionCapsRuntimeSupport.automaticSetupDisabledKey)
            )
            return nil
        }
        guard needed.managedCaps, let current = try SessionCapsRuntimeSupport.selected() else {
            onAdmissionEnvironment?(.init(intermediateUsage: nil, occupied: [], foreignCapsOwner: nil))
            return nil
        }
        let device = current.device
        let occupied: Set<UInt32>
        // Who else maps Caps on this keyboard, read in the same pass; the
        // engine turns it into a verdict on every rule that needs Caps Lock.
        let conflict = await Task.detached { try? SessionCapsRuntimeSupport.capsConflict(on: device) }.value
        let foreignOwner = conflict.map { _ in String(localized: "Another app") }
        do {
            occupied = try await Task.detached { try SessionCapsRuntimeSupport.occupiedIntermediates(own: device) }.value
        } catch {
            // Unknown is not free, but refusing every start over an unreadable
            // property is worse: the lease still refuses a Caps or intermediate
            // row on the chosen keyboard itself.
            AppLogger.shared.warn("[SessionRuntime] Could not read other key mappings for the Caps intermediate: \(error)")
            occupied = []
        }
        let admission = SessionCapsRuntimeSupport.admit(configPath: path, runtimeHost: .current(), occupied: occupied)
        onAdmissionEnvironment?(.init(intermediateUsage: admission.intermediateUsage, occupied: occupied,
                                      foreignCapsOwner: foreignOwner))
        guard admission.managedCaps else {
            // The worker then runs paused. Keep the reason past the start,
            // which clears errors, so Status and the warning still say it.
            if case let .invalid(reason) = admission.result {
                sessionCapsPaused = String(localized: "Caps Lock rules are off: \(reason). Your other rules keep working.")
            }
            return nil
        }
        if let lost = sessionCapsDisconnectedName {
            // Automatic setup found exactly one other keyboard (see
            // guides/driverless-caps-lock.md); say where Caps rules went.
            sessionCapsNotice = if let newName = SessionCapsSelectionStore.shared.savedName {
                String(localized: "\(lost) was disconnected. Caps Lock rules now apply to \(newName).")
            } else {
                String(localized: "\(lost) was disconnected. Caps Lock rules now apply to your other keyboard.")
            }
            sessionCapsDisconnectedName = nil
        }
        let selection = current.with(intermediateUsage: admission.intermediateUsage)
        if selection != current {
            AppLogger.shared
                .info("[SessionRuntime] Caps intermediate moved from \(SessionCapsIntermediate.label(current.intermediateUsage)) to \(SessionCapsIntermediate.label(selection.intermediateUsage))")
            try SessionCapsSelectionStore.shared.save(selection)
        }
        return selection
    }

    /// Worker failures that call for a fresh start through ordinary admission.
    enum CapsRestart: String, Equatable {
        /// A reload changed what Caps Lock needs; admission picks a free key.
        case profileChanged = "Caps Lock profile changed"
        /// The leased keyboard is gone; the next start runs paused or
        /// re-chooses automatically when exactly one keyboard is left.
        case keyboardDisconnected = "Caps Lock keyboard disconnected"
    }

    static func capsRestart(after failure: String?) -> CapsRestart? {
        switch failure {
        case SessionCapsRuntimeSupport.profileChangedReason: .profileChanged
        case SessionCapsRuntimeSupport.keyboardDisconnectedReason: .keyboardDisconnected
        default: nil
        }
    }

    /// The parent chose a keyboard, but the worker's report shows no lease
    /// for this launch: the worker admitted the profile paused.
    static func workerPausedCaps(intended: Bool, managedCapsGeneration: String?, nonce: String) -> Bool {
        intended && managedCapsGeneration != nonce
    }

    nonisolated static func capsCoverageWarning(_ coverage: SessionRuntimeReport.CapsCoverage) -> String? {
        if coverage.inventoryUnavailable == true {
            return String(
                localized: "KeyPath cannot check newly connected keyboards for Caps Lock rules right now. Existing keyboard rules keep working; check Settings → Status → Caps Lock remapping."
            )
        }
        if coverage.covered < coverage.eligible {
            return String(
                localized: "Caps Lock rules work on \(coverage.covered) of \(coverage.eligible) selected keyboards. Check keyboard details in Settings → Status → Caps Lock remapping. Your other rules keep working."
            )
        }
        if coverage.withheld > 0 {
            return coverage.withheld == 1
                ? String(localized: "Caps Lock rules could not be verified on 1 connected keyboard. Check Settings → Status → Caps Lock remapping. Your other rules keep working.")
                : String(localized: "Caps Lock rules could not be verified on \(coverage.withheld) connected keyboards. Check Settings → Status → Caps Lock remapping. Your other rules keep working.")
        }
        return nil
    }

    /// While a disconnected keyboard's choice is kept (`displaced`), check
    /// every two seconds for it at the same port and restart onto it. Polls
    /// hidutil only in that state; any other start or a new boot ends it.
    func watchForCapsReconnect(generation: UInt64) {
        sessionCapsReconnectTask?.cancel()
        sessionCapsReconnectTask = nil
        guard capsSelections.displaced != nil else { return }
        sessionCapsReconnectTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, sessionStartIsCurrent(generation),
                      let displaced = capsSelections.displaced?.data else { return }
                let state = await Task.detached {
                    SessionCapsRuntimeSupport.reconnectState(displaced: displaced,
                                                             boot: try? SessionCapsRuntimeSupport.bootSessionUUID(),
                                                             devices: { try SessionCapsHIDUtilTransport.inventory().devices })
                }.value
                if state == .stale {
                    capsSelections.setDisplaced(nil, name: nil)
                    return
                }
                guard state == .back, !Task.isCancelled else { continue }
                if await restartOntoReturnedKeyboard(generation: generation) { return }
            }
        }
    }

    /// Restarts only when that start would take the keyboard back. Otherwise the choice stays kept,
    /// and the next watch would see the same keyboard and restart again, for ever.
    func restartOntoReturnedKeyboard(generation: UInt64) async -> Bool {
        let picks = capsSetupPicksKeyboard
        guard await Task.detached(operation: { picks() }).value, !Task.isCancelled,
              sessionStartIsCurrent(generation) else { return false }
        sessionCapsReconnectTask = nil
        AppLogger.shared.info("[SessionRuntime] Caps keyboard is back at the same port; restarting onto it")
        _ = await restartKanata(reason: "Caps Lock keyboard reconnected")
        return true
    }

    /// How long a launched worker may stay in `starting` before it is retired.
    static let sessionStartupTimeout: Duration = .seconds(20)

    /// The reloaded profile no longer uses Caps Lock; nothing is paused.
    func clearCapsPaused() {
        guard sessionCapsPaused != nil || sessionCapsDisconnectedName != nil else { return }
        sessionCapsPaused = nil
        sessionCapsDisconnectedName = nil
        notifyStateChanged()
    }

    /// Why a running session leaves Caps Lock rules inactive. nil when the
    /// user turned Caps Lock setup off: Settings already says so.
    static func capsPausedMessage(disconnected: String?, setupOff: Bool) -> String? {
        guard !setupOff else { return nil }
        guard let disconnected else {
            return String(localized: "Caps Lock rules are paused; your other rules keep working. Choose a keyboard in Settings → Status → Caps Lock remapping to turn them back on.")
        }
        return String(
            localized: "\(disconnected) was disconnected. Caps Lock rules are paused; your other rules keep working. Choose a keyboard in Settings → Status → Caps Lock remapping to turn them back on."
        )
    }

    /// The worker's last report, current or not, for incident diagnostics.
    func lastSessionReportForDiagnostics() -> (report: SessionRuntimeReport, current: Bool)? {
        guard let report = sessionReportReader?.read() else { return nil }
        return (report, currentSessionReport() == report)
    }

    private static func runtimeKeyAccess(_ report: SessionRuntimeReport) -> PermissionOracle.RuntimeKeyAccess {
        .init(
            runtimeAccessibility: report.accessibility, keyAccess: report.effectiveInputAccess,
            source: report.inputAccessSource ?? "session-process.apple-api", timestamp: report.timestamp,
            fromFreshProcess: report.state == .capabilities
        )
    }
}

/// One retry across all transient causes and worker replacements prevents alternating failure loops.
/// A persistent failure must leave normal typing available.
struct TapRecoveryBudget {
    enum Decision: Equatable { case retry, missingAccess, unavailable, cooldown, exhausted }

    // A successful launch alone does not establish stability. Keep the last
    // three attempt times across replacement workers, including failed starts.
    private var attempts: [ContinuousClock.Instant] = []
    var nextAttempt: ContinuousClock.Instant? {
        attempts.last.map { $0 + .seconds(60) }
    }

    private(set) var handledNonce: String?

    static func handles(_ cause: String) -> Bool {
        cause == "tap-disabled-observed" || cause == "tap-disabled-by-timeout" || cause == "output-queue-overrun"
    }

    func decision(now: ContinuousClock.Instant, access: PermissionOracle.Status?) -> Decision {
        if case .denied? = access { return .missingAccess }
        guard access?.isReady == true else { return .unavailable }
        if attempts.count == 3, let oldest = attempts.first, now - oldest < .seconds(600) { return .exhausted }
        if let nextAttempt, now < nextAttempt { return .cooldown }
        return .retry
    }

    mutating func recordAttempt(now: ContinuousClock.Instant, nonce: String) {
        handledNonce = nonce
        if attempts.count == 3 { attempts.removeFirst() }
        attempts.append(now)
    }
}
