import Foundation
import KeyPathCore
import KeyPathRulesCore

extension RuleCollectionsManager {
    /// Publish source changes written by a separate KeyPath process after its
    /// configuration operation has settled. Recovery already rereads the Leader
    /// setting; a restored backup can change the shortcut list settings too.
    func refreshExternallyAppliedRules() async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            let before = snapshotRuleState()
            guard let refreshed = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            preferencesService.reloadShortcutListGenerationInput()
            return refreshed != before
        }
    }

    /// Put the running window manager's keys into the live config, or take them out.
    /// The person's rules are read again first and saved exactly as they were. They
    /// didn't ask for this, so a failure is returned, never announced.
    func applyWindowManagerMenu(_ menu: WindowManagerMenu?) async -> Bool {
        configurationService.windowManagerMenu = menu
        do {
            return try await withStagedRuleMutation { @MainActor [self] permit in
                // Nothing to write before rules have loaded, or with the rule off.
                guard ruleCollections.contains(where: { $0.id == RuleCollectionIdentifier.windowManagerMenu && $0.isEnabled }) else { return true }
                try await recoverRuleState(mutationPermit: permit)
                return await commitRuleMutationResult(snapshot: snapshotRuleState(), automatic: true, mutationPermit: permit).success
            }
        } catch {
            AppLogger.shared.warn("⚠️ [WindowManagers] Menu not saved: \(error.localizedDescription)")
            return false
        }
    }

    /// The command line tool doesn't know which window manager is running, so a
    /// config it writes has no menu. Add it back.
    func restoreWindowManagerMenu() async {
        guard let menu = configurationService.windowManagerMenu, !menu.rows.isEmpty,
              let config = try? String(contentsOfFile: configurationService.configurationPath, encoding: .utf8),
              !config.contains("(deflayer \(WindowManagerMenu.layer)")
        else { return }
        _ = await applyWindowManagerMenu(menu)
    }

    /// Restore only a verifiable managed snapshot, through the same retained write as edits.
    /// Current handwritten config and changed generation inputs fail closed.
    func restoreConfigurationBackup(_ backup: BackupInfo) async -> SaveResult {
        await withRuleMutation(failure: SaveResult.failure(RuleBackupSnapshot.Failure.requiresManagedRestore)) { [self] permit in
            do {
                try await recoverRuleState(mutationPermit: permit)
                let before = snapshotRuleState()
                let backupSnapshot = try RuleBackupSnapshot.read(backup)
                let candidate = try backupSnapshot.decodedRules()
                let defaults = preferencesService.persistenceDefaults
                let backupPreferences = backupSnapshot.generationPreferences
                let preferenceChanges = try backupPreferences?.changes(from: defaults) ?? []
                let shortcutInput = try backupPreferences?.shortcutInput()
                ruleCollections = candidate.collections
                customRules = candidate.customRules
                let result = await SaveCoordinator(configurationService: configurationService).saveRuleState(
                    manager: self, mutationPermit: permit,
                    preferenceChanges: preferenceChanges,
                    leaderKeyPreference: backupPreferences?.leader,
                    shortcutListGenerationInput: shortcutInput,
                    restoringBackupContent: backupSnapshot.config,
                    restoringManagedBackup: backupSnapshot.wasManagedWrite == true,
                    reloadHandler: onRulesChanged
                )
                if !result.success {
                    ruleCollections = before.collections
                    customRules = before.customRules
                }
                refreshLayerIndicatorState()
                if result.success {
                    // A backup holds every layout but QWERTY, so one without a layout was QWERTY.
                    followSavedLayout(missingMeansQWERTY: true)
                    preferencesService.reloadLeaderKeyPreference(from: defaults)
                    preferencesService.reloadShortcutListGenerationInput(from: defaults)
                    NotificationCenter.default.post(name: .ruleCollectionsChanged, object: nil)
                }
                return result
            } catch { return .failure(error) }
        }
    }

    /// Turn everything off except macOS Function Keys and remove every custom rule,
    /// then reload from the saved files. Works when those files are damaged.
    func resetToDefaults() async throws {
        let defaults = RuleCollectionCatalog().defaultCollections().map { collection in
            var collection = collection
            collection.isEnabled = collection.id == RuleCollectionIdentifier.macFunctionKeys
            return collection
        }
        try await configurationService.setAsideUnusableLocks()
        try await withStagedRuleMutation { @MainActor [self] permit in
            try await configurationService.resetRuleState(
                to: defaults, collectionStore: ruleCollectionStore, customStore: customRulesStore,
                installedPackTracker: installedPackTracker, mutationPermit: permit,
                preferenceDefaults: preferencesService.persistenceDefaults
            )
            ruleCollections = defaults
            customRules = []
        }
        await bootstrap()
    }

    /// Persist shortcut-list generation settings only with the generated
    /// configuration that uses them. The preference service keeps its prior
    /// in-memory value until the retained write is accepted or deferred.
    @discardableResult
    func applyShortcutListGenerationInput(_ input: ShortcutListGenerationInput) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let defaults = preferencesService.persistenceDefaults
            let changes: [RecoverableRuleWrite.PreferenceChange]
            do {
                changes = try [
                    .contextHUDTriggerMode(
                        before: defaults.object(forKey: RecoverableRuleWrite.PreferenceRole.contextHUDTriggerMode.key),
                        after: input.triggerMode.rawValue
                    ),
                    .contextHUDHoldDelayPreset(
                        before: defaults.object(forKey: RecoverableRuleWrite.PreferenceRole.contextHUDHoldDelayPreset.key),
                        after: input.holdDelayPreset.rawValue
                    ),
                    .contextHUDHoldDelayCustomMs(
                        before: defaults.object(forKey: RecoverableRuleWrite.PreferenceRole.contextHUDHoldDelayCustomMs.key),
                        after: input.customHoldDelayMs
                    )
                ]
            } catch {
                onError?(error.localizedDescription)
                return false
            }

            let result = await SaveCoordinator(configurationService: configurationService).saveRuleState(
                manager: self,
                mutationPermit: permit,
                preferenceChanges: changes,
                shortcutListGenerationInput: input,
                callerShowsRefusal: true,
                reloadHandler: onRulesChanged
            )
            guard result.success else {
                restore(snapshot)
                reportFailure(result.error, context: String(localized: "Leader Key"))
                return false
            }
            preferencesService.reloadShortcutListGenerationInput(from: defaults)
            return true
        }
    }

    /// Apply device targeting as a retained configuration write. The candidate
    /// selection is deliberately not published to the synchronous cache until
    /// the daemon has restarted successfully; a rejected restart restores both
    /// the selection file and the previous generated configuration.
    @discardableResult
    func applyDeviceSelections(
        _ selections: [DeviceSelection],
        restartHandler: @escaping @MainActor @Sendable () async -> Bool
    ) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let reloadHandler: () async -> ReloadResult = {
                let restarted = await restartHandler()
                return ReloadResult(
                    success: restarted,
                    response: nil,
                    errorMessage: restarted ? nil : String(localized: "Kanata could not restart with the selected keyboards"),
                    disposition: restarted ? .applied : .rejected
                )
            }
            let result = await SaveCoordinator(configurationService: configurationService).saveRuleState(
                manager: self,
                mutationPermit: permit,
                deviceSelections: selections,
                callerShowsRefusal: true,
                reloadHandler: reloadHandler
            )
            guard result.success else {
                restore(snapshot)
                reportFailure(result.error, context: String(localized: "keyboard selection"))
                return false
            }
            NotificationCenter.default.post(name: .kanataConfigChanged, object: nil)
            return true
        }
    }

    /// Admission precedes snapshots and mutation. Nested internal calls carry an
    /// explicit permit; callbacks without one fail rather than deadlock/reenter.
    func withRuleMutation<Result: Sendable>(
        using permit: ConfigurationOperationGate.Permit? = nil,
        failure: Result,
        _ operation: @escaping @MainActor @Sendable (ConfigurationOperationGate.Permit) async -> Result
    ) async -> Result {
        do {
            return try await withStagedRuleMutation(using: permit) { @MainActor admitted in
                await operation(admitted)
            }
        } catch is CancellationError {
            return failure
        } catch {
            onError?(error.localizedDescription)
            return failure
        }
    }

    /// Recover interrupted source writes and refresh normally committed source
    /// state before taking the next root-editor snapshot.
    func recoverAndSnapshotRuleState(mutationPermit: ConfigurationOperationGate.Permit) async -> RuleStateSnapshot? {
        do {
            try await recoverRuleState(mutationPermit: mutationPermit)
            return snapshotRuleState()
        } catch is CancellationError {
            return nil
        } catch {
            onError?(error.localizedDescription)
            return nil
        }
    }

    /// Throwing preparation for save owners that report their own failure result.
    func recoverRuleState(mutationPermit: ConfigurationOperationGate.Permit) async throws {
        try await configurationService.recoverPendingAppKeymapWrite(mutationPermit: mutationPermit)
        let recovered = try await configurationService.recoverPendingRuleWrite(
            collectionStore: ruleCollectionStore, customStore: customRulesStore,
            mutationPermit: mutationPermit, preferenceDefaults: preferencesService.persistenceDefaults
        )
        if pendingLeaderKeyPreference == nil {
            preferencesService.reloadLeaderKeyPreference(from: preferencesService.persistenceDefaults)
        }
        try await refreshRuleStateAtMutationAdmission(
            recovered: recovered,
            mutationPermit: mutationPermit
        )
    }

    /// A cooperating peer can commit a new source revision without leaving a
    /// recovery journal. Reload once after this operation acquires its lease so
    /// a later rejected edit cannot restore the manager's stale in-memory arrays.
    /// Do not reload again for trusted nested calls: they intentionally operate
    /// on the candidate staged by their enclosing root operation.
    func refreshRuleStateAtMutationAdmission(
        recovered: Bool,
        mutationPermit: ConfigurationOperationGate.Permit
    ) async throws {
        let needsRefresh = lastRuleStateRefreshOperationID != mutationPermit.operationID
            || needsRecoveredRuleStateRefresh
            || recovered
            || observedRuleRecoveryRevision != configurationService.ruleRecoveryRevision
        if needsRefresh {
            let collectionSourceURL = await ruleCollectionStore.persistenceURL
            let customRuleSourceURL = await customRulesStore.persistenceURL
            let hasPersistedCollections = FileManager.default.fileExists(atPath: collectionSourceURL.path)
            let hasPersistedCustomRules = FileManager.default.fileExists(atPath: customRuleSourceURL.path)
            let collections = try await ruleCollectionStore.loadForMutation()
            let rules = try await customRulesStore.loadForMutation()
            // A missing source has no newer revision to recover. Keep the
            // manager's bootstrap/test state until its first successful save;
            // an existing (including intentionally empty) file remains the
            // authoritative source and malformed data still fails closed.
            if hasPersistedCollections {
                let catalog = RuleCollectionCatalog()
                ruleCollections = collections.map(catalog.addingAvailablePresets)
            }
            if hasPersistedCustomRules {
                customRules = rules
            }
            bringBackChosenLayout()
            needsRecoveredRuleStateRefresh = false
            observedRuleRecoveryRevision = configurationService.ruleRecoveryRevision
            lastRuleStateRefreshOperationID = mutationPermit.operationID
            refreshLayerIndicatorState()
        }
        // The configuration owner retains this requirement across app/rule/raw
        // editors sharing it, including failed recovery after journal removal.
        _ = try await configurationService.applyRecoveredRuntimeIfNeeded(mutationPermit: mutationPermit, reloadHandler: onRulesChanged)
    }

    /// Preserve the editor's existing enable policy while sharing preparation and
    /// settlement. The Boolean means newly enabled AND committed, not applied.
    func updateCollectionSettings(id: UUID, enableExisting: Bool = true,
                                  mutationPermit: ConfigurationOperationGate.Permit? = nil,
                                  update: @escaping @MainActor @Sendable (inout RuleCollection) -> Void) async -> Bool
    {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let existing = ruleCollections.first(where: { $0.id == id })
            guard var candidate = existing ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id }) else { return false }
            let wasNewlyEnabled = existing == nil || (enableExisting && !candidate.isEnabled)
            update(&candidate)
            if enableExisting || existing == nil { candidate.isEnabled = true }
            if let index = ruleCollections.firstIndex(where: { $0.id == id }) { ruleCollections[index] = candidate }
            else { ruleCollections.append(candidate) }
            refreshLayerIndicatorState()
            guard await commitRuleMutation(snapshot: snapshot, failureContext: candidate.name, mutationPermit: permit) else { return false }
            return wasNewlyEnabled
        }
    }

    /// Compatibility for editor callers that only need committed/not committed.
    @discardableResult
    func commitRuleMutation(snapshot: RuleStateSnapshot, skipReload: Bool = false, failureContext: String? = nil,
                            leaderPreferenceBefore: LeaderPreferenceSnapshot? = nil,
                            keymapBefore: (id: String, includePunctuation: Bool)? = nil,
                            mutationPermit: ConfigurationOperationGate.Permit) async -> Bool
    {
        await commitRuleMutationResult(snapshot: snapshot, skipReload: skipReload, failureContext: failureContext,
                                       leaderPreferenceBefore: leaderPreferenceBefore, keymapBefore: keymapBefore,
                                       mutationPermit: mutationPermit).success
    }

    /// A pack whose own rules are off is off, whoever turned them off. A leftover
    /// record would show it as on, refuse to turn it on, and bring it back at launch.
    /// A pack that manages others keeps its record, which holds what turning it off
    /// restores. So does a pack it has switched off for as long as it is on.
    func recordingPacksTurnedOff(
        in change: InstalledPackTracker.RecordChange?
    ) async -> (change: InstalledPackTracker.RecordChange?, turnedOff: [InstalledPackRecord]) {
        let tracker = change?.tracker ?? installedPackTracker
        // An unreadable pack file must not stop a rule from being saved.
        guard var installed = try? await tracker.validateForMutation() else { return (change, []) }
        if let change {
            installed.subtract(change.replacedPackIDs)
            if change.record == nil { installed.remove(change.packID) } else { installed.insert(change.packID) }
            installed.formUnion(change.alsoRestored.map(\.packID))
        }
        let switchedOff = Set(installed.compactMap(PackRegistry.pack(id:)).flatMap { $0.managedDefaults.filter(\.disableOnInstall).map(\.collectionID) })
        let off = Set(ruleCollections.filter { !$0.isEnabled }.map(\.id))
        let turnedOff = await tracker.allInstalled().filter { record in
            guard record.packID != change?.packID, let pack = PackRegistry.pack(id: record.packID),
                  !pack.visualOnly, pack.managedDefaults.isEmpty, let own = pack.associatedCollectionID
            else { return false }
            return off.contains(own) && !switchedOff.contains(own)
        }
        guard let first = turnedOff.first else { return (change, []) }
        var combined = change ?? .init(tracker: tracker, removing: first.packID)
        combined.replacedPackIDs.formUnion(turnedOff.map(\.packID))
        return (combined, turnedOff)
    }

    /// A clash found while loading stops nothing, and nobody was changing a rule.
    func clashAtLaunch(_ error: Error) -> String? {
        guard isLoadingRules, case let KeyPathError.configuration(.mappingConflicts(conflicts)) = error else { return nil }
        let clashes = conflicts.map(\.userExplanation).joined(separator: "\n\n")
        return clashes + "\n\n" + String(localized: "All your rules are still saved, and your last working setup stays in use. The next time you change a rule, KeyPath asks which one to keep.")
    }

    /// Every change that didn't happen says so. Cancelling is the person's own choice.
    func reportFailure(_ error: Error?, context: String?, detail: String = "") {
        guard let error, !(error is CancellationError) else { return }
        let message = clashAtLaunch(error) ?? context.map { String(localized: "Could not save \($0): \(error.localizedDescription)") } ?? error.localizedDescription
        onError?(message + detail)
        SoundManager.shared.playErrorSound()
    }

    /// The save owner restores files/runtime; the manager restores its in-memory
    /// candidate without regenerating over the recovered or externally edited files.
    @discardableResult
    func commitRuleMutationResult(snapshot: RuleStateSnapshot, skipReload: Bool = false, failureContext: String? = nil, leaderPreferenceBefore: LeaderPreferenceSnapshot? = nil,
                                  keymapBefore: (id: String, includePunctuation: Bool)? = nil,
                                  packRecord: InstalledPackTracker.RecordChange? = nil,
                                  reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
                                  resolvesMappingConflicts: Bool = true,
                                  automatic: Bool = false,
                                  mutationPermit: ConfigurationOperationGate.Permit) async -> SaveResult
    {
        let preparedLeaderPreference = pendingLeaderKeyPreference ?? preferencesService.leaderKeyPreference
        let preparedKeymap = (id: activeKeymapId, includePunctuation: keymapIncludesPunctuation)
        var preferenceChanges: [RecoverableRuleWrite.PreferenceChange] = []
        do {
            if leaderPreferenceBefore != nil {
                try preferenceChanges.append(.leader(
                    before: leaderPreferenceBefore?.data,
                    after: JSONEncoder().encode(preparedLeaderPreference)
                ))
            }
        } catch {
            pendingLeaderKeyPreference = nil
            ruleCollections = snapshot.collections
            customRules = snapshot.customRules
            refreshLayerIndicatorState()
            reportFailure(error, context: failureContext)
            return .failure(error)
        }
        let result = await SaveCoordinator(configurationService: configurationService).saveRuleState(
            manager: self, mutationPermit: mutationPermit, packRecord: packRecord,
            preferenceChanges: preferenceChanges,
            leaderKeyPreference: leaderPreferenceBefore == nil ? nil : preparedLeaderPreference,
            resolvesMappingConflicts: resolvesMappingConflicts,
            automatic: automatic,
            callerShowsRefusal: !automatic,
            reloadHandler: skipReload ? nil : (reloadHandler ?? onRulesChanged)
        )
        pendingLeaderKeyPreference = nil
        guard result.success else {
            ruleCollections = snapshot.collections
            customRules = snapshot.customRules
            var preferenceRecoveryDetail = ""
            if let leaderPreferenceBefore {
                if preferencesService.leaderKeyPreference != leaderPreferenceBefore.value {
                    preferenceRecoveryDetail = " " + String(localized: "A newer leader-key preference was preserved.")
                }
            }
            if let keymapBefore {
                activeKeymapId = keymapBefore.id
                keymapIncludesPunctuation = keymapBefore.includePunctuation
                KeymapPreferences.restoreFailedSelection(
                    attemptedID: preparedKeymap.id, attemptedPunctuation: preparedKeymap.includePunctuation,
                    previousID: keymapBefore.id, previousPunctuation: keymapBefore.includePunctuation,
                    userDefaults: keymapPreferences
                )
            }
            refreshLayerIndicatorState()
            if automatic {
                AppLogger.shared.warn("⚠️ [Rules] Automatic save failed: \(result.error?.localizedDescription ?? "unknown")")
            } else {
                reportFailure(result.error, context: failureContext, detail: preferenceRecoveryDetail)
            }
            return result
        }
        ruleSaves += 1
        if leaderPreferenceBefore != nil {
            preferencesService.reloadLeaderKeyPreference(from: preferencesService.persistenceDefaults)
        }
        NotificationCenter.default.post(name: .ruleCollectionsChanged, object: nil)
        return result
    }
}
