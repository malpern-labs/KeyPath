// M1 Gallery MVP — install/uninstall packs by converting their binding
// templates into CustomRule entries on RuleCollectionsManager, tagged with
// the pack id so uninstall can find and remove them.
//
// PackInstaller is the only place pack state changes; the Gallery/Pack Detail
// UI calls these methods and does not mutate CustomRules or config directly.

import Foundation
import KeyPathCore
import KeyPathRulesCore

@MainActor
public final class PackInstaller {
    public static let shared = PackInstaller()

    enum ManagedDefaultInstallPolicy: Equatable, Sendable {
        case promptWhenCustomized
        case useRecommended
    }

    private let applyManagedDefault: (@MainActor () -> Bool)?
    private let restoreManagedDefaults: (@MainActor () -> Bool)?

    init(
        applyManagedDefault: (@MainActor () -> Bool)? = nil,
        restoreManagedDefaults: (@MainActor () -> Bool)? = nil
    ) {
        self.applyManagedDefault = applyManagedDefault
        self.restoreManagedDefaults = restoreManagedDefaults
    }

    // MARK: - Errors

    public enum InstallError: LocalizedError {
        case noRuleCollectionsManager
        case saveFailed(String)
        /// One or more other packs the user has installed are mutually
        /// exclusive with this one. Carries conflicting pack IDs and names
        /// so the UI can auto-resolve or display them in a dialog.
        case mutuallyExclusive(conflicts: [(id: String, name: String)])
        /// A required external app/dependency isn't installed. Carries
        /// the dependency display name and a website URL the UI can
        /// surface as a "Get it →" CTA.
        case dependencyMissing(name: String, websiteURL: URL)
        /// Admission found something the user must decide (or that blocks).
        /// The UI shows the preview and calls `install` again with `.confirmed`.
        case needsReview(PackInstallPreview)

        public var errorDescription: String? {
            switch self {
            case .noRuleCollectionsManager:
                return "RuleCollectionsManager is not available. The app may not be fully initialised."
            case let .saveFailed(reason):
                return String(localized: "Could not save pack rules: \(reason)")
            case let .mutuallyExclusive(conflicts):
                let names = conflicts.map(\.name).joined(separator: ", ")
                return String(localized: "Conflicts with \(names). Turn that pack off first to enable this one.")
            case let .dependencyMissing(name, _):
                return String(localized: "\(name) isn't installed.")
            case let .needsReview(preview):
                let replacementExplanation = preview.replacement.map { [$0.explanation] } ?? []
                return (replacementExplanation + preview.items.map(\.presentation.title)).joined(separator: "; ")
            }
        }
    }

    // MARK: - Public API

    /// Recover before reading installed state, including metadata-only operations
    /// that would otherwise overwrite the pending transaction's record revision.
    func recoverAndValidateState(manager: RuleCollectionsManager, tracker: InstalledPackTracker,
                                 permit: ConfigurationOperationGate.Permit) async throws
    {
        try await manager.configurationService.recoverPendingAppKeymapWrite(mutationPermit: permit)
        let recovered = try await manager.configurationService.recoverPendingRuleWrite(
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore,
            mutationPermit: permit, installedPackTracker: tracker,
            preferenceDefaults: manager.preferencesService.persistenceDefaults
        )
        manager.preferencesService.reloadLeaderKeyPreference(from: manager.preferencesService.persistenceDefaults)
        do {
            try await manager.refreshRuleStateAtMutationAdmission(recovered: recovered, mutationPermit: permit)
        } catch let error as KeyPathError {
            if case let .configuration(.loadFailed(reason)) = error {
                throw InstallError.saveFailed(reason)
            }
            throw error
        }
        try await tracker.validateForMutation()
    }

    /// Change only a visual capability's installed record. Legacy Rules toggles
    /// use this narrower operation; catalog installation still enforces its
    /// dependency/conflict gates before entering here. Nonvisual packs must use install/uninstall.
    @discardableResult
    func setVisualPackEnabled(
        _ pack: Pack, enabled: Bool, quickSettingValues: [String: Int]? = nil,
        manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async throws -> InstalledPackRecord? {
        try await manager.configurationService.operationGate.withOperation(using: mutationPermit) { @MainActor [self] permit in
            guard pack.visualOnly else { throw InstallError.saveFailed("This operation requires a visual-only pack") }
            try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            let previous = await installedPackTracker.record(for: pack.id)
            let record: InstalledPackRecord?
            if enabled {
                let next = InstalledPackRecord(packID: pack.id, version: pack.version, installedAt: Date(),
                                               quickSettingValues: quickSettingValues ?? previous?.quickSettingValues ?? [:])
                do { try await installedPackTracker.upsert(next) }
                catch {
                    guard await restoreInstallRecord(previous, packID: pack.id, installedPackTracker: installedPackTracker) else {
                        throw InstallError.saveFailed("visual-only installed-pack record could not be saved and the previous state could not be fully restored")
                    }
                    throw error
                }
                record = next
            } else {
                try await installedPackTracker.remove(packID: pack.id)
                record = nil
            }
            // Settle the capability only after its record commits, before releasing admission.
            if installedPackTracker === InstalledPackTracker.shared, pack.id == PackRegistry.keystrokeHistory.id {
                KeystrokeHistoryService.shared.applyPackState(enabled)
            }
            return record
        }
    }

    /// Repair the existing enabled-collection/missing-record case using persisted
    /// sources under admission. Never turn a failed write into an installed result.
    func reconcileInstallRecord(
        for pack: Pack, manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared
    ) async throws -> InstalledPackRecord? {
        try await manager.configurationService.operationGate.withOperation { @MainActor permit in
            try await self.recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            if let existing = await installedPackTracker.record(for: pack.id) { return existing }
            guard let collectionID = pack.associatedCollectionID else { return nil }
            let loaded = await manager.ruleCollectionStore.loadCollectionsDetailed()
            guard !loaded.wasFullReset, loaded.failedCollectionNames.isEmpty else {
                throw InstallError.saveFailed(String(localized: "Rule collections could not be read completely"))
            }
            guard loaded.collections.contains(where: { $0.id == collectionID && $0.isEnabled }) else { return nil }
            let record = InstalledPackRecord(packID: pack.id, version: pack.version, installedAt: Date(), quickSettingValues: [:])
            try await installedPackTracker.upsert(record)
            return record
        }
    }

    /// Install a pack. Expands its binding templates into `CustomRule`s
    /// tagged with the pack's id, adds them to the user's rules, and
    /// regenerates the kanata config (which hot-reloads kanata).
    ///
    /// - Parameter pack: the pack to install.
    /// - Parameter quickSettingValues: user-chosen values for the pack's
    ///   quick settings. Missing keys fall back to the pack's defaults.
    /// - Parameter collectionConfiguration: An explicit configuration for the
    ///   pack's associated collection. Collection-backed and system packs apply
    ///   it atomically with enabling the collection.
    /// - Parameter managedDefaultPolicy: Controls whether a system pack asks
    ///   before replacing a customized managed collection. Onboarding can use
    ///   `.useRecommended` after the user has explicitly approved the change.
    /// - Parameter autoResolveCollectionConflicts: Whether a collection-backed
    ///   pack may automatically disable conflicting rules while it is enabled.
    /// - Parameter additionalCollectionIDsToDisable: Related catalog
    ///   collections to turn off in the same transaction.
    /// - Parameter manager: the app's RuleCollectionsManager. Required.
    /// - Parameter skipFinalReload: Persist and validate the resulting config
    ///   without notifying the runtime; the caller owns the live reload.
    /// - Parameter reloadHandler: Optional application callback kept inside the
    ///   retained write, including rollback. Used by onboarding to recover a
    ///   stopped runtime without committing a rejected candidate first.
    /// - Returns: the install record persisted for this pack.
    @discardableResult
    func install(
        _ pack: Pack,
        quickSettingValues: [String: Int] = [:],
        collectionConfiguration: RuleCollectionConfiguration? = nil,
        managedDefaultPolicy: ManagedDefaultInstallPolicy = .promptWhenCustomized,
        autoResolveCollectionConflicts: Bool = true,
        additionalCollectionIDsToDisable: Set<UUID> = [],
        manager: RuleCollectionsManager,
        skipFinalReload: Bool = false,
        reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
        installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil,
        admission: PackInstallAdmission = .unchecked,
        managedSettingDecisions: [UUID: PackInstallPreview.ManagedSettingDecision] = [:]
    ) async throws -> InstalledPackRecord {
        var additionalCollectionIDsToDisable = additionalCollectionIDsToDisable
        var rulesToDisable: Set<UUID> = []
        var bindingsToSkip: Set<PackInstallPreview.Binding> = []
        var packsToRemove: Set<String> = []
        var replacement: Pack?
        let managedPackIDsToDisable = packsDisabledOnInstall(of: pack)
        switch admission {
        case .checked:
            break
        case let .confirmed(collections, rules, packs, skips):
            additionalCollectionIDsToDisable.formUnion(collections)
            rulesToDisable = rules
            bindingsToSkip = skips
            if let other = Self.homeRowSwitchSource(for: pack), packs == [other.id], let id = other.associatedCollectionID {
                replacement = other
                additionalCollectionIDsToDisable.insert(id)
            } else {
                packsToRemove = packs.subtracting(managedPackIDsToDisable)
            }
        case .unchecked:
            if let id = pack.associatedCollectionID, let reason = RuleCollectionCatalog.driverlessUnavailableReason(for: id) {
                throw InstallError.saveFailed(reason)
            }
        }
        let checksAdmission = if case .unchecked = admission { false } else { true }
        let replacedPackIDs = Set(replacement.map { [$0.id] } ?? [])
        let resolvedSettings = pack.resolvedQuickSettings(overrides: quickSettingValues)
        let skippedRuleInputs = Set(bindingsToSkip.compactMap { binding -> String? in
            if case let .rule(input) = binding { return input }
            return nil
        })
        return try await manager.withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
            try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            AppLogger.shared.log(
                "📦 [PackInstaller] Installing pack '\(pack.name)' (id=\(pack.id), v\(pack.version))"
            )

            let requestedCollections = collectionsForInstall(
                pack: pack, current: manager.ruleCollections,
                associatedCollectionConfiguration: collectionConfiguration
            )
            let reviewedCollections = omittingBindings(bindingsToSkip, from: requestedCollections, pack: pack)
            if !pack.isSystemPack, checksAdmission {
                let remaining = await admissionPreview(
                    for: pack, manager: manager, installedPackTracker: installedPackTracker,
                    proposedCollections: reviewedCollections, ignoringCollections: additionalCollectionIDsToDisable,
                    ignoringRules: rulesToDisable, ignoringPacks: replacedPackIDs,
                    quickSettings: resolvedSettings, skippingRuleInputs: skippedRuleInputs, removingPacks: packsToRemove
                )
                if remaining.requiresConfirmation {
                    switch admission {
                    case .checked:
                        throw InstallError.needsReview(remaining)
                    case .confirmed:
                        let current = await admissionPreview(
                            for: pack, manager: manager, installedPackTracker: installedPackTracker,
                            proposedCollections: requestedCollections, quickSettings: resolvedSettings
                        )
                        throw InstallError.needsReview(current)
                    case .unchecked:
                        break
                    }
                }
            }

            let previewedSystemCollections: [RuleCollection]?
            if pack.isSystemPack {
                let proposed = collectionsForInstall(
                    pack: pack, current: manager.ruleCollections,
                    associatedCollectionConfiguration: collectionConfiguration
                ) { managed, current, _ in
                    reviewedManagedSetting(managedSettingDecisions[managed.collectionID], for: current) ?? true
                }
                let reviewed = omittingBindings(bindingsToSkip, from: proposed, pack: pack)
                try await checkSystemPackConflicts(
                    for: pack, admission: admission, manager: manager, tracker: installedPackTracker,
                    proposedCollections: proposed, disablingCollections: additionalCollectionIDsToDisable,
                    disablingRules: rulesToDisable, skippingBindings: bindingsToSkip,
                    removingPacks: packsToRemove, managedSettingDecisions: managedSettingDecisions
                )
                previewedSystemCollections = reviewed
            } else {
                previewedSystemCollections = nil
            }

            try await enforcePreInstallGates(
                for: pack,
                manager: manager,
                installedPackTracker: installedPackTracker,
                ignoringPacks: replacedPackIDs.union(managedPackIDsToDisable).union(packsToRemove)
            )
            for other in packsToRemove.sorted() {
                try await uninstall(packID: other, manager: manager, installedPackTracker: installedPackTracker,
                                    mutationPermit: permit)
            }
            // Visual-only packs (e.g. KindaVim Mode Display) don't touch the
            // kanata config at all — install just persists the tracker record
            // so other parts of the app (overlay, mode monitor) can react to
            // "this pack is active". No collection toggle, no reload.
            if pack.visualOnly {
                guard let record = try await setVisualPackEnabled(pack, enabled: true, quickSettingValues: resolvedSettings,
                                                                  manager: manager, installedPackTracker: installedPackTracker,
                                                                  mutationPermit: permit)
                else { throw InstallError.saveFailed("Visual pack activation returned no installed record") }
                return record
            }

            // The pre-install snapshot travels inside the journaled record.
            if let previewedSystemCollections {
                let before = manager.snapshotRuleState()
                let managedSnapshot = try snapshotManagedCollections(pack: pack, manager: manager)
                var decisions = managedSettingDecisions
                let proposed = collectionsForInstall(
                    pack: pack, current: before.collections,
                    associatedCollectionConfiguration: collectionConfiguration
                ) { managed, current, catalogConfiguration in
                    if let previous = reviewedManagedSetting(decisions[managed.collectionID], for: current) {
                        return previous
                    }
                    let useRecommended = shouldApplyManagedDefault(
                        managed, to: current, catalogConfiguration: catalogConfiguration, packName: pack.name,
                        policy: managedDefaultPolicy
                    )
                    decisions[managed.collectionID] = .init(previousConfiguration: current.configuration, useRecommended: useRecommended)
                    return useRecommended
                }
                let reviewed = omittingBindings(bindingsToSkip, from: proposed, pack: pack)
                if reviewed != previewedSystemCollections {
                    try await checkSystemPackConflicts(
                        for: pack, admission: admission, manager: manager, tracker: installedPackTracker,
                        proposedCollections: proposed, disablingCollections: additionalCollectionIDsToDisable,
                        disablingRules: rulesToDisable, skippingBindings: bindingsToSkip,
                        removingPacks: [], managedSettingDecisions: decisions
                    )
                }
                manager.ruleCollections = disablingCollections(additionalCollectionIDsToDisable, in: reviewed)
                manager.customRules = disablingRules(rulesToDisable, in: before.customRules)
                let record = InstalledPackRecord(packID: pack.id, version: pack.version,
                                                 installedAt: Date(), quickSettingValues: resolvedSettings,
                                                 managedCollectionSnapshot: managedSnapshot)
                manager.refreshLayerIndicatorState()
                try await commitPreparedPackRules(manager: manager, snapshot: before,
                                                  record: .init(tracker: installedPackTracker, record: record),
                                                  skipReload: skipFinalReload, reloadHandler: reloadHandler, permit: permit)
                AppLogger.shared.log("✅ [PackInstaller] Installed system pack '\(pack.name)'")
                return record
            }

            let ruleStateSnapshot = manager.snapshotRuleState()
            let customRulesBeforeInstall = ruleStateSnapshot.customRules
            if !rulesToDisable.isEmpty {
                manager.customRules = disablingRules(rulesToDisable, in: customRulesBeforeInstall)
            }

            // Commit the collection and installation record as one revision.
            if let collectionID = pack.associatedCollectionID {
                let reviewed = reviewedCollections.first { $0.id == collectionID }
                let record = InstalledPackRecord(
                    packID: pack.id, version: pack.version,
                    installedAt: Date(), quickSettingValues: resolvedSettings
                )
                let result = await manager.toggleCollectionResult(
                    id: collectionID,
                    isEnabled: true,
                    autoResolveConflicts: autoResolveCollectionConflicts && replacedPackIDs.isEmpty,
                    bypassOwnershipCheck: true,
                    configurationOverride: bindingsToSkip.isEmpty ? collectionConfiguration : reviewed?.configuration,
                    mappingsOverride: bindingsToSkip.isEmpty ? nil : reviewed?.mappings,
                    additionalCollectionIDsToDisable: additionalCollectionIDsToDisable,
                    skipReload: skipFinalReload,
                    reloadHandler: reloadHandler,
                    packRecord: .init(tracker: installedPackTracker, record: record, replacing: replacedPackIDs),
                    mutationPermit: permit
                )
                guard result.success else {
                    if !rulesToDisable.isEmpty {
                        manager.customRules = customRulesBeforeInstall
                        manager.refreshLayerIndicatorState()
                    }
                    if let cancellation = result.error as? CancellationError { throw cancellation }
                    throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not enable associated rule collection")
                }
                AppLogger.shared.log(
                    "✅ [PackInstaller] Installed pack '\(pack.name)' via collection toggle (id=\(collectionID))"
                )
                return record
            }

            // Prepare the entire custom-rule pack before writing. The metadata and
            // all rules remain one recoverable revision through runtime application.
            let rules = pack.renderBindings(quickSettings: resolvedSettings).filter { !skippedRuleInputs.contains($0.input) }
            for (index, rule) in rules.enumerated() {
                guard await manager.updateCustomRuleInMemory(rule, mutationPermit: permit) else {
                    manager.ruleCollections = ruleStateSnapshot.collections
                    manager.customRules = ruleStateSnapshot.customRules
                    manager.refreshLayerIndicatorState()
                    throw InstallError.saveFailed("rule \(index + 1) of \(rules.count) could not be prepared")
                }
            }
            var record = InstalledPackRecord(packID: pack.id, version: pack.version,
                                             installedAt: Date(), quickSettingValues: resolvedSettings)
            if !skippedRuleInputs.isEmpty { record.skippedRuleInputs = skippedRuleInputs.sorted() }
            try await commitPreparedPackRules(manager: manager, snapshot: ruleStateSnapshot,
                                              record: .init(tracker: installedPackTracker, record: record),
                                              skipReload: skipFinalReload, reloadHandler: reloadHandler, permit: permit)

            AppLogger.shared.log(
                "✅ [PackInstaller] Installed pack '\(pack.name)': \(rules.count) binding(s)"
            )
            return record
        }
    }

    /// Uninstall a pack. Removes every `CustomRule` tagged with this pack's
    /// id, regenerates the config, and drops the install record.
    func uninstall(
        packID: String,
        manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async throws {
        try await manager.withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
            try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            AppLogger.shared.log("📦 [PackInstaller] Uninstalling pack '\(packID)'")

            // Visual-only packs just clear the tracker record; no kanata
            // changes to revert.
            if let pack = PackRegistry.pack(id: packID), pack.visualOnly {
                try await setVisualPackEnabled(pack, enabled: false, manager: manager,
                                               installedPackTracker: installedPackTracker, mutationPermit: permit)
                return
            }

            if let pack = PackRegistry.pack(id: packID), pack.isSystemPack {
                let before = manager.snapshotRuleState()
                let installed = await installedPackTracker.record(for: packID)
                do {
                    let didRestore = try await restoreOrKeepOnUninstall(pack: pack, manager: manager,
                                                                        installedSnapshot: installed?.managedCollectionSnapshot)
                    if let collectionID = pack.associatedCollectionID,
                       let index = manager.ruleCollections.firstIndex(where: { $0.id == collectionID })
                    {
                        manager.ruleCollections[index].isEnabled = false
                    }
                    manager.refreshLayerIndicatorState()
                    let candidate = manager.snapshotRuleState()
                    let removal = InstalledPackTracker.RecordChange(tracker: installedPackTracker, removing: packID)
                    var result = await savePreparedPackRules(manager: manager, snapshot: before, record: removal, permit: permit)
                    // Preserve the existing known-conflict fallback, but only for
                    // generation conflicts, never for runtime or file failures.
                    if !result.success, didRestore,
                       let error = result.error as? KeyPathError,
                       case .configuration(.mappingConflicts) = error
                    {
                        restorePreparedRuleState(candidate, manager: manager)
                        if disableRestoreConflictCollections(for: pack, manager: manager) {
                            result = await savePreparedPackRules(manager: manager, snapshot: before, record: removal, permit: permit)
                        }
                    }
                    guard result.success else {
                        throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not apply managed collection restore")
                    }
                    removeManagedSnapshot(for: pack, configDirectory: URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true))
                    AppLogger.shared.log("✅ [PackInstaller] Uninstalled system pack '\(packID)' (restored=\(didRestore))")
                } catch {
                    restorePreparedRuleState(before, manager: manager)
                    throw error
                }
                return
            }

            // Collection-backed packs uninstall by disabling the associated
            // built-in collection; they don't have their own CustomRules to
            // remove.
            if let pack = PackRegistry.pack(id: packID),
               let collectionID = pack.associatedCollectionID
            {
                let result = await manager.toggleCollectionResult(id: collectionID, isEnabled: false, bypassOwnershipCheck: true,
                                                                  packRecord: .init(tracker: installedPackTracker, removing: packID), mutationPermit: permit)
                guard result.success else {
                    throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not disable associated rule collection")
                }
                AppLogger.shared.log(
                    "✅ [PackInstaller] Uninstalled pack '\(packID)' via collection toggle off (id=\(collectionID))"
                )
                return
            }

            let snapshot = manager.snapshotRuleState()
            let packRules = snapshot.customRules.filter { $0.packSource == packID }
            guard !packRules.isEmpty else {
                try await installedPackTracker.remove(packID: packID)
                return
            }
            manager.customRules.removeAll { $0.packSource == packID }
            try await commitPreparedPackRules(manager: manager, snapshot: snapshot,
                                              record: .init(tracker: installedPackTracker, removing: packID),
                                              permit: permit)

            AppLogger.shared.log(
                "✅ [PackInstaller] Uninstalled pack '\(packID)': removed \(packRules.count) rule(s)"
            )
        }
    }

    /// Update the tap/hold outputs on an installed pack binding. Used by
    /// Pack Detail's embedded picker so changing the Tap or Hold preset
    /// immediately rewrites the underlying `CustomRule` and triggers a
    /// Kanata config reload.
    ///
    /// If `tap` / `hold` is nil that side is left unchanged. If the rule is
    /// currently a simple remap (no dual-role behavior) but a `hold` value
    /// is supplied, it gets upgraded to a dual-role binding.
    ///
    /// Returns true if a rule was found, updated, and saved.
    @discardableResult
    func updateTapHold(
        packID: String,
        input: String,
        tap: String? = nil,
        hold: String? = nil,
        manager: RuleCollectionsManager
    ) async -> Bool {
        await manager.withRuleMutation(failure: false) { @MainActor permit in
            guard let recovered = await manager.recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let snapshot = recovered.customRules
            let normalizedInput = input.lowercased()
            guard var rule = snapshot.first(where: {
                $0.packSource == packID && $0.input.lowercased() == normalizedInput
            }) else {
                AppLogger.shared.log(
                    "⚠️ [PackInstaller] updateTapHold: no rule found for pack '\(packID)' input '\(input)'"
                )
                return false
            }

            let existingDual: DualRoleBehavior? = {
                if case let .dualRole(dr) = rule.behavior { return dr }
                return nil
            }()

            let newTap = tap ?? existingDual?.tapActionString ?? rule.action.outputString
            let newHold = hold ?? existingDual?.holdActionString

            if let newHold, !newHold.isEmpty {
                rule.action = .keystroke(key: newTap)
                rule.behavior = .dualRole(
                    DualRoleBehavior(
                        tapAction: KanataBehaviorRenderer.parseActionString(newTap),
                        holdAction: KanataBehaviorRenderer.parseActionString(newHold),
                        tapTimeout: existingDual?.tapTimeout ?? 200,
                        holdTimeout: existingDual?.holdTimeout ?? 200,
                        activateHoldOnOtherKey: existingDual?.activateHoldOnOtherKey ?? true,
                        quickTap: existingDual?.quickTap ?? false,
                        customTapKeys: existingDual?.customTapKeys ?? [],
                        useOppositeHand: existingDual?.useOppositeHand ?? false,
                        useOppositeHandRelease: existingDual?.useOppositeHandRelease ?? false,
                        useReleaseOrder: existingDual?.useReleaseOrder ?? false,
                        requirePriorIdleOverrideMs: existingDual?.requirePriorIdleOverrideMs
                    )
                )
            } else {
                // Simple remap (no hold).
                rule.action = .keystroke(key: newTap)
                rule.behavior = nil
            }

            let ok = await manager.saveCustomRule(rule, skipReload: false, mutationPermit: permit)
            if ok {
                AppLogger.shared.log(
                    "✅ [PackInstaller] updateTapHold: pack '\(packID)' input '\(input)' tap='\(newTap)' hold='\(newHold ?? "—")'"
                )
            } else {
                AppLogger.shared.log(
                    "❌ [PackInstaller] updateTapHold: save failed for pack '\(packID)' input '\(input)'"
                )
            }
            return ok
        }
    }

    /// Is this pack currently installed?
    public func isInstalled(packID: String) async -> Bool {
        await InstalledPackTracker.shared.isInstalled(packID: packID)
    }

    /// Current quick-setting values for an installed pack.
    public func quickSettings(for packID: String) async -> [String: Int] {
        let rec = await InstalledPackTracker.shared.record(for: packID)
        return rec?.quickSettingValues ?? [:]
    }

    /// Update quick settings on an already-installed pack. Re-applies the
    /// settings to the underlying config/rules and persists the new values.
    ///
    /// For **rule-based packs**: removes old CustomRules and re-renders with new settings.
    /// For **collection-backed packs**: updates the collection's timing config directly.
    func updateQuickSettings(
        packID: String,
        newValues: [String: Int],
        manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async throws {
        try await manager.withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
            try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            guard let pack = PackRegistry.pack(id: packID) else {
                throw InstallError.saveFailed("pack not found in registry: \(packID)")
            }
            guard var record = await installedPackTracker.record(for: packID) else {
                throw InstallError.saveFailed("pack is not installed: \(packID)")
            }

            // Merge new values into existing settings
            var mergedSettings = record.quickSettingValues
            for (key, value) in newValues {
                mergedSettings[key] = value
            }

            // Clamp to valid ranges
            let resolved = pack.resolvedQuickSettings(overrides: mergedSettings)

            let snapshot = manager.snapshotRuleState()
            var hasRuleChanges = false
            if let collectionID = pack.associatedCollectionID {
                if let holdTimeout = resolved["holdTimeout"] {
                    guard let index = manager.ruleCollections.firstIndex(where: { $0.id == collectionID }),
                          case var .homeRowMods(config) = manager.ruleCollections[index].configuration
                    else {
                        throw InstallError.saveFailed(String(localized: "The pack's timing collection is missing or cannot be edited. Your settings were not changed."))
                    }
                    config.timing.tapWindow = holdTimeout
                    config.timing.holdDelay = holdTimeout
                    manager.ruleCollections[index].configuration = .homeRowMods(config)
                    hasRuleChanges = true
                }
            } else if !pack.bindings.isEmpty {
                manager.customRules.removeAll { $0.packSource == packID }
                let skippedRuleInputs = Set(record.skippedRuleInputs ?? [])
                for rule in pack.renderBindings(quickSettings: resolved) where !skippedRuleInputs.contains(rule.input) {
                    guard await manager.updateCustomRuleInMemory(rule, mutationPermit: permit) else {
                        restorePreparedRuleState(snapshot, manager: manager)
                        throw InstallError.saveFailed("updated pack rules could not be prepared")
                    }
                }
                hasRuleChanges = true
            }

            record.quickSettingValues = resolved
            if hasRuleChanges {
                try await commitPreparedPackRules(manager: manager, snapshot: snapshot,
                                                  record: .init(tracker: installedPackTracker, record: record),
                                                  permit: permit)
            } else {
                try await installedPackTracker.upsert(record)
            }

            AppLogger.shared.log(
                "✅ [PackInstaller] Updated quick settings for '\(pack.name)': \(resolved)"
            )
        }
    }

    /// One application/recovery boundary for prepared pack rule mutations.
    private func commitPreparedPackRules(
        manager: RuleCollectionsManager, snapshot: RuleCollectionsManager.RuleStateSnapshot,
        record: InstalledPackTracker.RecordChange, skipReload: Bool = false,
        reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
        permit: ConfigurationOperationGate.Permit
    ) async throws {
        let result = await savePreparedPackRules(manager: manager, snapshot: snapshot, record: record,
                                                 skipReload: skipReload, reloadHandler: reloadHandler, permit: permit)
        guard result.success else {
            if result.error is CancellationError { throw CancellationError() }
            throw InstallError.saveFailed(result.error?.localizedDescription ?? String(localized: "Pack change could not be committed"))
        }
    }

    private func savePreparedPackRules(
        manager: RuleCollectionsManager, snapshot: RuleCollectionsManager.RuleStateSnapshot,
        record: InstalledPackTracker.RecordChange, skipReload: Bool = false,
        reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
        permit: ConfigurationOperationGate.Permit
    ) async -> SaveResult {
        let result = await SaveCoordinator(configurationService: manager.configurationService).saveRuleState(
            manager: manager, mutationPermit: permit, packRecord: record,
            reloadHandler: skipReload ? nil : (reloadHandler ?? manager.onRulesChanged)
        )
        if result.success { manager.notificationCenter.post(name: .ruleCollectionsChanged, object: nil) }
        else { restorePreparedRuleState(snapshot, manager: manager) }
        return result
    }

    private func restorePreparedRuleState(_ snapshot: RuleCollectionsManager.RuleStateSnapshot,
                                          manager: RuleCollectionsManager)
    {
        manager.ruleCollections = snapshot.collections
        manager.customRules = snapshot.customRules
        manager.refreshLayerIndicatorState()
    }

    // MARK: - Pre-install gates

    /// Install gates the admission engine cannot express. Pack-vs-pack mutual
    /// exclusion is now declared in the registry (`conflictsWith`) and the
    /// KindaVim app requirement in `Pack.requires`; both reach the user through
    /// `admissionPreview`. What remains: the retired KindaVim rule collection,
    /// preserved on disk for upgraders, must not be enabled alongside the pack.
    private func enforcePreInstallGates(
        for pack: Pack,
        manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker,
        ignoringPacks: Set<String> = []
    ) async throws {
        if pack.id == PackRegistry.kindaVim.id,
           manager.ruleCollections.contains(where: { $0.id == RuleCollectionIdentifier.kindaVim && $0.isEnabled })
        {
            throw InstallError.mutuallyExclusive(conflicts: [(id: RuleCollectionIdentifier.kindaVim.uuidString, name: String(localized: "Legacy KindaVim rules"))])
        }
        // Unchecked installs keep the old behaviour: conflicts first, then the app.
        let installed = await Set(installedPackTracker.allInstalled().map(\.packID))
        let conflicts = PackDependencyChecker.conflicts(for: pack.id, installedPackIDs: installed.subtracting(ignoringPacks))
        if !conflicts.isEmpty {
            throw InstallError.mutuallyExclusive(conflicts: conflicts.map {
                (id: $0.packID, name: PackRegistry.pack(id: $0.packID)?.name ?? $0.packID)
            })
        }
        for case let .externalApp(name, path) in pack.requires where !FileManager.default.fileExists(atPath: path) {
            throw InstallError.dependencyMissing(name: name, websiteURL: URL(string: "https://kindavim.app")!)
        }
    }

    private static func homeRowSwitchSource(for pack: Pack) -> Pack? {
        switch pack.id {
        case PackRegistry.homeRowMods.id: PackRegistry.homeRowArrows
        case PackRegistry.homeRowArrows.id: PackRegistry.homeRowMods
        default: nil
        }
    }

    // MARK: - Admission preview (phase 4c)

    /// What installing `pack` would change, from the admission engine, before any
    /// write. `ignoringCollections`/`ignoringRules` are parties the user already
    /// chose to turn off in a confirmed install.
    func admissionPreview(
        for pack: Pack, manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker = .shared,
        proposedCollections: [RuleCollection]? = nil,
        ignoringCollections: Set<UUID> = [], ignoringRules: Set<UUID> = [], ignoringPacks: Set<String> = [],
        quickSettings: [String: Int] = [:], skippingRuleInputs: Set<String> = [], removingPacks: Set<String> = [],
        profile: BackendCapabilityProfile = .shared,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) async -> PackInstallPreview {
        let projected = proposedCollections ?? collectionsForInstall(pack: pack, current: manager.ruleCollections)
        var collections = projected.filter { !manager.isNeovimAppScopedReference($0) }
        let ownCollectionIDs = Set(pack.managedCollectionIDs)
        let inactivePackIDs = ignoringPacks.union(packsDisabledOnInstall(of: pack)).union(removingPacks)
        var installed = await Set(installedPackTracker.allInstalled().map(\.packID)).subtracting(inactivePackIDs)
        let removedCollections = removingPacks.compactMap { PackRegistry.pack(id: $0)?.associatedCollectionID }
        var disabling = ignoringCollections.union(removedCollections)
        var replacement: PackInstallPreview.Replacement?
        if let other = Self.homeRowSwitchSource(for: pack),
           let otherCollectionID = other.associatedCollectionID,
           PackDependencyChecker.conflicts(for: pack.id, installedPackIDs: installed).map(\.packID) == [other.id]
        {
            let explanation: String
            if pack.id == PackRegistry.homeRowArrows.id {
                explanation = String(localized: "Holding F will open the arrow-key layer. Home Row Mods will be turned off.")
            } else {
                let config = collections.first { $0.id == pack.associatedCollectionID }?.configuration.homeRowModsConfig ?? HomeRowModsConfig()
                if config.enabledKeys.contains("f"), config.holdMode == .modifiers,
                   let modifier = config.modifierAssignments["f"], ["lmet", "rmet"].contains(modifier)
                {
                    explanation = String(localized: "Holding F will act as Command instead of opening the arrow-key layer. Home Row Arrows will be turned off.")
                } else {
                    explanation = String(localized: "Your Home Row Mods settings will take effect. Home Row Arrows will be turned off.")
                }
            }
            replacement = .init(packID: other.id, name: other.name, explanation: explanation)
            disabling.insert(otherCollectionID)
            installed.remove(other.id)
        }
        collections = disablingCollections(disabling, in: collections)
        let retainedRules = manager.customRules.filter { rule in
            guard let source = rule.packSource else { return true }
            return !removingPacks.contains(source)
        }
        var rules = disablingRules(ignoringRules, in: retainedRules)
        let incomingRules = if !pack.visualOnly, pack.associatedCollectionID == nil, !pack.isSystemPack {
            pack.renderBindings(quickSettings: pack.resolvedQuickSettings(overrides: quickSettings))
                .filter { !skippingRuleInputs.contains($0.input) }
        } else {
            [CustomRule]()
        }
        let ownRuleIDs = Set(incomingRules.map(\.id))
        rules += incomingRules
        let state = manager.admissionState(collections: collections, customRules: rules,
                                           installedPackIDs: installed.union([pack.id]))
        let involvesPack: (AdmissionSubject) -> Bool = { subject in
            switch subject {
            case let .collection(id): ownCollectionIDs.contains(id)
            case let .customRule(id): ownRuleIDs.contains(id)
            case let .pack(id): id == pack.id
            case .named: false
            }
        }
        let name = RuleCollectionsManager.nameLookup(state)
        let verdicts = AdmissionEngine.evaluate(
            state, profile: profile, fileExists: fileExists, checkChordGroupOverlaps: true
        ).filter { verdict in
            if involvesPack(verdict.subject) { return true }
            if case let .conflict(_, _, parties, _) = verdict.reason { return parties.contains(where: involvesPack) }
            if case let .packConflict(other, _) = verdict.reason { return other == pack.id }
            return false
        }
        var disable: [(subject: AdmissionSubject, id: UUID, label: String)] = []
        var remove: [(packID: String, label: String)] = []
        var seen = Set<String>()
        let items = verdicts.map { verdict -> PackInstallPreview.Item in
            let presented = AdmissionVerdictPresenter.present(verdict, name: name)
            let presentation = AdmissionPresentation(
                title: presented.title, explanation: presented.explanation,
                options: presented.options.filter { !involvesPack($0.subject) || verdict.severity == .blocking }
            )
            for option in presentation.options where seen.insert(option.id).inserted {
                switch option.subject {
                case let .collection(id) where !ownCollectionIDs.contains(id): disable.append((option.subject, id, option.label))
                case let .customRule(id) where !ownRuleIDs.contains(id): disable.append((option.subject, id, option.label))
                case let .pack(id) where id != pack.id: remove.append((id, option.label))
                default: break
                }
            }
            let skips = skipOptions(for: verdict, incomingRules: incomingRules,
                                    incomingCollections: collections.filter { ownCollectionIDs.contains($0.id) })
            return PackInstallPreview.Item(severity: verdict.severity, presentation: presentation, skipOptions: skips)
        }
        return PackInstallPreview(packID: pack.id, items: items, replacement: replacement,
                                  disableOptions: disable, removeOptions: remove)
    }

    private func skipOptions(
        for verdict: AdmissionVerdict, incomingRules: [CustomRule], incomingCollections: [RuleCollection]
    ) -> [PackInstallPreview.SkipOption] {
        guard case let .conflict(key, layer, parties, _) = verdict.reason else { return [] }

        var options = incomingRules.filter { parties.contains(.customRule($0.id)) }.map { rule in
            PackInstallPreview.SkipOption(id: .rule(input: rule.input), label: rule.displayTitle)
        }
        for collection in incomingCollections where parties.contains(.collection(collection.id)) {
            if let activator = collection.momentaryActivator,
               activator.sourceLayer.displayName == layer,
               AdmissionEngine.bindingInput(activator.input) == key
            {
                return []
            }
            let countBefore = options.count
            switch collection.configuration {
            case .list, .table:
                for mapping in collection.mappings where AdmissionEngine.bindingInput(mapping.input) == key
                    && (key.contains(" ") || collection.targetLayer.displayName == layer)
                {
                    options.append(.init(id: .mapping(collectionID: collection.id, input: mapping.input),
                                         label: "\(mapping.input) → \(mapping.action.displayName)"))
                }
            case let .chordGroups(config):
                for chord in config.groups.flatMap(\.chords) where chord.isEnabled {
                    let keys = AdmissionEngine.chordInput(chord.keys)
                    if keys == key || (!key.contains(" ") && keys.split(separator: " ").contains(Substring(key))) {
                        let chordLabel = chord.keys.map { $0.uppercased() }.joined(separator: "+")
                        options.append(.init(id: .chord(collectionID: collection.id, chordID: chord.id),
                                             label: "\(chordLabel) → \(chord.action.displayName)"))
                    }
                }
            default:
                break
            }
            guard options.count > countBefore else { return [] }
        }
        return options
    }

    private func omittingBindings(
        _ bindings: Set<PackInstallPreview.Binding>, from collections: [RuleCollection], pack: Pack
    ) -> [RuleCollection] {
        guard !bindings.isEmpty else { return collections }
        let owned = Set(pack.managedCollectionIDs)
        return collections.map { collection in
            guard owned.contains(collection.id) else { return collection }
            var result = collection
            switch collection.configuration {
            case .list, .table:
                result.mappings.removeAll { bindings.contains(.mapping(collectionID: collection.id, input: $0.input)) }
            case var .chordGroups(config):
                for group in config.groups.indices {
                    for chord in config.groups[group].chords.indices
                        where bindings.contains(.chord(collectionID: collection.id, chordID: config.groups[group].chords[chord].id))
                    {
                        config.groups[group].chords[chord].isEnabled = false
                    }
                }
                result.configuration = .chordGroups(config)
            default:
                break
            }
            return result
        }
    }

    // MARK: - Helpers

    private func restoreInstallRecord(
        _ previousRecord: InstalledPackRecord?,
        packID: String,
        installedPackTracker: InstalledPackTracker
    ) async -> Bool {
        do {
            if let previousRecord {
                try await installedPackTracker.upsert(previousRecord)
            } else {
                try await installedPackTracker.remove(packID: packID)
            }
            return true
        } catch {
            // A failed atomic write leaves the prior on-disk record intact.
            // The tracker reads committed disk state, so no speculative cache
            // can claim the compensating write succeeded.
            AppLogger.shared.errorUnlessQuietTest(
                "❌ [PackInstaller] Could not persist tracker rollback for '\(packID)': \(error)"
            )
            return false
        }
    }

    // MARK: - Generic Managed Collection Lifecycle

    private func checkSystemPackConflicts(
        for pack: Pack, admission: PackInstallAdmission, manager: RuleCollectionsManager, tracker: InstalledPackTracker,
        proposedCollections: [RuleCollection], disablingCollections: Set<UUID>, disablingRules: Set<UUID>,
        skippingBindings: Set<PackInstallPreview.Binding>, removingPacks: Set<String>,
        managedSettingDecisions: [UUID: PackInstallPreview.ManagedSettingDecision]
    ) async throws {
        if case .unchecked = admission { return }
        let reviewed = omittingBindings(skippingBindings, from: proposedCollections, pack: pack)
        var review = await admissionPreview(
            for: pack, manager: manager, installedPackTracker: tracker, proposedCollections: reviewed,
            ignoringCollections: disablingCollections, ignoringRules: disablingRules, removingPacks: removingPacks
        )
        guard review.requiresConfirmation else { return }
        if !disablingCollections.isEmpty || !disablingRules.isEmpty || !skippingBindings.isEmpty || !removingPacks.isEmpty {
            review = await admissionPreview(for: pack, manager: manager, installedPackTracker: tracker,
                                            proposedCollections: proposedCollections)
        }
        review.managedSettingDecisions = managedSettingDecisions
        throw InstallError.needsReview(review)
    }

    private func packsDisabledOnInstall(of pack: Pack) -> Set<String> {
        let disabledCollections = Set(pack.managedDefaults.filter(\.disableOnInstall).map(\.collectionID))
        guard !disabledCollections.isEmpty else { return [] }
        return Set(PackRegistry.starterKit.compactMap { other in
            guard other.id != pack.id, !other.visualOnly, !other.isSystemPack,
                  let collectionID = other.associatedCollectionID, disabledCollections.contains(collectionID)
            else { return nil }
            return other.id
        })
    }

    private func snapshotManagedCollections(
        pack: Pack,
        manager: RuleCollectionsManager
    ) throws -> PackCollectionSnapshot {
        let encoder = JSONEncoder()
        var entries: [PackCollectionSnapshot.Entry] = []

        for managed in pack.managedDefaults {
            let collection = manager.ruleCollections.first { $0.id == managed.collectionID }
            let configJSON = try encoder.encode(collection?.configuration ?? .list)
            entries.append(PackCollectionSnapshot.Entry(
                collectionID: managed.collectionID,
                wasEnabled: collection?.isEnabled ?? false,
                configurationJSON: configJSON
            ))
        }

        return PackCollectionSnapshot(packID: pack.id, entries: entries)
    }

    private func collectionsForInstall(
        pack: Pack,
        current: [RuleCollection],
        associatedCollectionConfiguration: RuleCollectionConfiguration? = nil,
        chooseRecommended: (ManagedCollectionDefault, RuleCollection, RuleCollectionConfiguration?) -> Bool = { _, _, _ in true }
    ) -> [RuleCollection] {
        guard !pack.managedCollectionIDs.isEmpty else { return current }
        let catalog = RuleCollectionCatalog().defaultCollections()
        var collections = current

        func ensureIndex(for id: UUID) -> Int? {
            if let index = collections.firstIndex(where: { $0.id == id }) { return index }
            guard let collection = catalog.first(where: { $0.id == id }) else { return nil }
            collections.append(collection)
            return collections.count - 1
        }

        if let associated = pack.associatedCollectionID, let index = ensureIndex(for: associated) {
            if let associatedCollectionConfiguration {
                collections[index].configuration = associatedCollectionConfiguration
            }
            collections[index].isEnabled = true
        }

        for managed in pack.managedDefaults {
            guard let index = ensureIndex(for: managed.collectionID) else { continue }
            if let recommended = managed.defaultConfiguration,
               chooseRecommended(managed, collections[index], catalog.first { $0.id == managed.collectionID }?.configuration)
            {
                collections[index].configuration = recommended
            }

            if managed.disableOnInstall {
                collections[index].isEnabled = false
            } else if managed.enableOnInstall {
                collections[index].isEnabled = true
            }
        }

        return collections
    }

    private func disablingCollections(_ ids: Set<UUID>, in collections: [RuleCollection]) -> [RuleCollection] {
        collections.map { collection in
            var collection = collection
            if ids.contains(collection.id) { collection.isEnabled = false }
            return collection
        }
    }

    private func disablingRules(_ ids: Set<UUID>, in rules: [CustomRule]) -> [CustomRule] {
        rules.map { rule in
            var rule = rule
            if ids.contains(rule.id) { rule.isEnabled = false }
            return rule
        }
    }

    private func shouldApplyManagedDefault(
        _ managed: ManagedCollectionDefault,
        to existingCollection: RuleCollection,
        catalogConfiguration: RuleCollectionConfiguration?,
        packName: String,
        policy: ManagedDefaultInstallPolicy
    ) -> Bool {
        guard policy == .promptWhenCustomized,
              existingCollection.isEnabled,
              let recommended = managed.defaultConfiguration,
              existingCollection.configuration != recommended,
              existingCollection.configuration != catalogConfiguration
        else {
            return true
        }

        if let applyManagedDefault { return applyManagedDefault() }

        let diffs = RuleCollectionConfiguration.diffSettings(
            current: existingCollection.configuration,
            proposed: recommended
        )

        return PackSettingsPrompts.useRecommended(
            packName: packName, collectionName: managed.displayName, diffs: diffs
        )
    }

    private func reviewedManagedSetting(
        _ decision: PackInstallPreview.ManagedSettingDecision?, for collection: RuleCollection
    ) -> Bool? {
        guard let decision, collection.isEnabled, collection.configuration == decision.previousConfiguration else { return nil }
        return decision.useRecommended
    }

    @discardableResult
    private func restoreOrKeepOnUninstall(
        pack: Pack,
        manager: RuleCollectionsManager,
        installedSnapshot: PackCollectionSnapshot?
    ) async throws -> Bool {
        let configDirectory = URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true)
        var snapshot = try installedSnapshot ?? PackCollectionSnapshot.loadForMutation(for: pack.id, configDirectory: configDirectory)
        if snapshot == nil, pack.id == "com.keypath.pack.vallack-system" {
            snapshot = try PackCollectionSnapshot.loadLegacyVallackForMutation(configDirectory: configDirectory)
        }
        guard let snapshot else {
            AppLogger.shared.log("⚠️ [PackInstaller] No snapshot found for '\(pack.id)' — skipping restore")
            return false
        }
        let ids = snapshot.entries.map(\.collectionID)
        guard snapshot.packID == pack.id, Set(ids).count == ids.count,
              Set(ids).isSubset(of: Set(pack.managedDefaults.map(\.collectionID)))
        else {
            throw InstallError.saveFailed(String(localized: "Saved settings do not match this pack; no changes were made"))
        }
        for entry in snapshot.entries {
            _ = try JSONDecoder().decode(RuleCollectionConfiguration.self, from: entry.configurationJSON)
        }

        let decoder = JSONDecoder()
        var userModified = false

        for entry in snapshot.entries {
            guard let i = manager.ruleCollections.firstIndex(where: { $0.id == entry.collectionID }) else {
                continue
            }

            let managed = pack.managedDefaults.first { $0.collectionID == entry.collectionID }
            if let appliedConfig = managed?.defaultConfiguration,
               manager.ruleCollections[i].configuration != appliedConfig
            {
                userModified = true
            }
        }

        // Build diffs for the restore dialog: current config vs previous (snapshot) config
        var allDiffs: [RuleCollectionConfiguration.SettingDiff] = []
        if userModified {
            for entry in snapshot.entries {
                guard let i = manager.ruleCollections.firstIndex(where: { $0.id == entry.collectionID }),
                      let previousConfig = try? decoder.decode(
                          RuleCollectionConfiguration.self, from: entry.configurationJSON
                      )
                else { continue }
                let diffs = RuleCollectionConfiguration.diffSettings(
                    current: manager.ruleCollections[i].configuration,
                    proposed: previousConfig
                )
                allDiffs.append(contentsOf: diffs)
            }
        }

        let shouldRestore: Bool = if !userModified {
            true
        } else if let restoreManagedDefaults {
            restoreManagedDefaults()
        } else {
            PackSettingsPrompts.restorePrevious(packName: pack.name, diffs: allDiffs)
        }

        if shouldRestore {
            for entry in snapshot.entries {
                guard let i = manager.ruleCollections.firstIndex(where: { $0.id == entry.collectionID }) else {
                    continue
                }
                if let restoredConfig = try? decoder.decode(
                    RuleCollectionConfiguration.self, from: entry.configurationJSON
                ) {
                    manager.ruleCollections[i].configuration = restoredConfig
                }
                manager.ruleCollections[i].isEnabled = entry.wasEnabled
            }
        }

        AppLogger.shared.log("📦 [PackInstaller] Uninstall restore for '\(pack.id)': restored=\(shouldRestore)")
        return shouldRestore
    }

    private func removeManagedSnapshot(for pack: Pack, configDirectory: URL) {
        PackCollectionSnapshot.remove(for: pack.id, configDirectory: configDirectory)
        if pack.id == "com.keypath.pack.vallack-system" {
            PackCollectionSnapshot.removeLegacyVallack(configDirectory: configDirectory)
        }
    }

    private func disableRestoreConflictCollections(
        for pack: Pack,
        manager: RuleCollectionsManager
    ) -> Bool {
        var changed = false

        for managed in pack.managedDefaults where managed.disableOnInstall {
            guard let i = manager.ruleCollections.firstIndex(where: { $0.id == managed.collectionID }),
                  manager.ruleCollections[i].isEnabled
            else {
                continue
            }

            manager.ruleCollections[i].isEnabled = false
            changed = true
            AppLogger.shared.log(
                "⚠️ [PackInstaller] Leaving '\(managed.displayName)' disabled because restored settings conflicted during uninstall"
            )
        }

        return changed
    }
}

// MARK: - Bridge: expose the current CustomRules list as a read-only snapshot

extension RuleCollectionsManager {
    /// Read-only snapshot of the current custom rules. PackInstaller uses
    /// this to find rules by `packSource` tag without needing access to the
    /// full manager state.
    func snapshotCurrentRules() async -> [CustomRule] {
        customRules
    }
}
