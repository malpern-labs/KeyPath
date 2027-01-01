import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

extension RuleCollectionsManager {
    // MARK: - Bootstrap

    /// Load rule collections and custom rules from persistent storage
    func bootstrap() async {
        isLoadingRules = true
        defer { isLoadingRules = false }
        await withRuleMutation(failure: ()) { [self] permit in
            do {
                try await configurationService.recoverPendingAppKeymapWrite(mutationPermit: permit)
                _ = try await configurationService.recoverPendingRuleWrite(
                    collectionStore: ruleCollectionStore, customStore: customRulesStore,
                    mutationPermit: permit, preferenceDefaults: preferencesService.persistenceDefaults
                )
                preferencesService.reloadLeaderKeyPreference(from: preferencesService.persistenceDefaults)
            } catch {
                onError?(String(localized: "Could not recover the previous rule edit: \(error.localizedDescription)"))
                return
            }
            // Restore keymap state first (before loading collections)
            restoreKeymapState()

            async let storedCollectionsTask = ruleCollectionStore.loadCollectionsDetailed()
            async let storedCustomRulesTask = customRulesStore.loadRules()

            let loadResult = await storedCollectionsTask
            let storedCustomRules = await storedCustomRulesTask

            ruleCollections = loadResult.collections
            customRules = storedCustomRules
            AppLogger.shared.log("📊 [RuleCollectionsManager] bootstrap: loaded \(customRules.count) custom rules from store")

            if !loadResult.failedCollectionNames.isEmpty || loadResult.wasFullReset {
                notifyConfigRecovery(loadResult)
            }

            ensureDefaultCollectionsIfNeeded()

            await restorePackCollections(lost: loadResult.notSaved)

            // Restore keymap collection if a non-identity layout was active
            if activeKeymapId != LogicalKeymap.qwertyUSId, activeKeymapId != LogicalKeymap.systemId {
                if var keymapCollection = KeymapMappingGenerator.generateCollection(
                    for: activeKeymapId,
                    includePunctuation: keymapIncludesPunctuation
                ) {
                    // Settling a clash can turn the layout off, and that choice must last.
                    let wasOff = ruleCollections.contains { $0.id == RuleCollectionIdentifier.keymapLayout && !$0.isEnabled }
                    // Remove any stale keymap collection first
                    ruleCollections.removeAll { $0.id == RuleCollectionIdentifier.keymapLayout }
                    // Insert at beginning so custom rules take priority
                    keymapCollection.isEnabled = !wasOff
                    ruleCollections.insert(keymapCollection, at: 0)
                    AppLogger.shared.log("⌨️ [RuleCollections] Restored keymap collection for \(activeKeymapId)")
                }
            }

            refreshLayerIndicatorState()

            let leaderSnapshot = snapshotLeaderPreference()
            let ruleSnapshot = snapshotRuleState()
            let didReconcileLeader = reconcileLeaderKeyFromCollection()

            if didReconcileLeader {
                _ = await commitRuleMutationResult(
                    snapshot: ruleSnapshot,
                    failureContext: "leader key",
                    leaderPreferenceBefore: leaderSnapshot,
                    resolvesMappingConflicts: false,
                    mutationPermit: permit
                )
            } else if await persistRules(asksAboutClashes: false, mutationPermit: permit).didPersist {
                await forgetPacksTurnedOff()
            }
        }
    }

    // MARK: - Pack Reconciliation

    /// Turn on an installed pack's collections that the rules file had lost. A collection
    /// that the file says is off stays off: the saved rules decide, never the pack's record.
    private func restorePackCollections(lost: Set<UUID>) async {
        guard !lost.isEmpty else { return }
        let installedRecords = await installedPackTracker.allInstalled()
        guard !installedRecords.isEmpty else { return }
        let packs = installedRecords.compactMap { PackRegistry.pack(id: $0.packID) }
        let disabledCollections = Set(packs.flatMap { $0.managedDefaults.filter(\.disableOnInstall).map(\.collectionID) })

        var fixedCount = 0

        for pack in packs {
            for collectionID in pack.managedCollectionIDs where lost.contains(collectionID) && !disabledCollections.contains(collectionID) {
                guard let index = ruleCollections.firstIndex(where: { $0.id == collectionID }) else {
                    continue
                }
                if !ruleCollections[index].isEnabled {
                    var candidate = ruleCollections[index]
                    candidate.isEnabled = true
                    if let conflict = conflictInfo(for: candidate) {
                        let keys = conflict.keys.sorted().joined(separator: ", ")
                        AppLogger.shared.log(
                            "⚠️ [Bootstrap] Skipped re-enabling '\(candidate.name)' for installed pack '\(pack.name)' because it conflicts with \(conflict.displayName) on \(keys)"
                        )
                        continue
                    }

                    ruleCollections[index].isEnabled = true
                    fixedCount += 1
                    AppLogger.shared.log(
                        "🔧 [Bootstrap] Reconciled: re-enabled '\(ruleCollections[index].name)' for installed pack '\(pack.name)'"
                    )
                }
            }
        }

        if fixedCount > 0 {
            AppLogger.shared.log("🔧 [Bootstrap] Pack reconciliation fixed \(fixedCount) collection(s)")
        }
    }

    /// Once the rules are saved, drop the records of packs whose rules are off. One that
    /// can't be dropped only waits for the next launch: lists already call that pack off.
    private func forgetPacksTurnedOff() async {
        for record in await recordingPacksTurnedOff(in: nil).turnedOff {
            do {
                try await installedPackTracker.remove(packID: record.packID)
                AppLogger.shared.log("🔧 [Bootstrap] Recorded \(record.packID) as off, like its rules")
            } catch {
                AppLogger.shared.warn("⚠️ [Bootstrap] Could not record \(record.packID) as off: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Config Recovery Notification

    private func notifyConfigRecovery(_ result: RuleCollectionStore.LoadResult) {
        let backedUp = result.backupPath != nil

        if result.wasFullReset {
            let body = backedUp
                ? String(localized: "All rule configurations were reset to defaults. Your previous config was backed up.")
                : String(localized: "All rule configurations were reset to defaults.")
            AppLogger.shared.log("⚠️ [Bootstrap] Full config reset. Backup: \(result.backupPath ?? "none")")
            Task { @MainActor in
                UserNotificationService.shared.notifyConfigEvent(
                    String(localized: "Configuration Reset"),
                    body: body,
                    key: "config.reset.full"
                )
            }
        } else {
            let names = result.failedCollectionNames
            let summary = names.count <= 3
                ? names.joined(separator: ", ")
                : String(localized: "\(names.prefix(3).joined(separator: ", ")) and \(names.count - 3) more")
            let body = backedUp
                ? String(localized: "\(summary) reset to defaults after an update. Your previous config was backed up.")
                : String(localized: "\(summary) reset to defaults after an update.")
            AppLogger.shared.log("⚠️ [Bootstrap] Partial config recovery: \(names.joined(separator: ", "))")
            Task { @MainActor in
                UserNotificationService.shared.notifyConfigEvent(
                    names.count == 1 ? String(localized: "1 Rule Reset") : String(localized: "\(names.count) Rules Reset"),
                    body: body,
                    key: "config.reset.partial"
                )
            }
        }
    }
}
