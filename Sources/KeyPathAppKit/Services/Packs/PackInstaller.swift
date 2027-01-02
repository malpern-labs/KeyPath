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
    private let restoreManagedDefaults: (@MainActor (String) throws -> Bool)?

    init(
        applyManagedDefault: (@MainActor () -> Bool)? = nil,
        restoreManagedDefaults: (@MainActor (String) throws -> Bool)? = nil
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
    /// Return installed catalog packs in registry order from that validated revision.
    @discardableResult
    func recoverAndValidateState(manager: RuleCollectionsManager, tracker: InstalledPackTracker,
                                 permit: ConfigurationOperationGate.Permit) async throws -> [Pack]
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
        let installedIDs = try await tracker.validateForMutation()
        return PackRegistry.starterKit.filter { installedIDs.contains($0.id) }
    }

    /// Recover before turning a pack off, which must work even when the list of installed packs is damaged.
    /// Returns the installed packs. Nil when it is: records can't change then, and must not be replaced.
    func recoverForTurningOff(manager: RuleCollectionsManager, tracker: InstalledPackTracker,
                              permit: ConfigurationOperationGate.Permit) async throws -> [Pack]?
    {
        do {
            return try await recoverAndValidateState(manager: manager, tracker: tracker, permit: permit)
        } catch {
            guard await (try? tracker.validateForMutation()) == nil else { throw error }
            return nil
        }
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
            if enabled {
                try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            } else if try await recoverForTurningOff(manager: manager, tracker: installedPackTracker, permit: permit) == nil {
                // Its record is all there is to change. Stop it recording at least, and say when it is off.
                if installedPackTracker === InstalledPackTracker.shared, pack.id == PackRegistry.keystrokeHistory.id {
                    KeystrokeHistoryService.shared.applyPackState(false)
                }
                throw InstallError.saveFailed(String(localized: "The list of installed packs is damaged. \(pack.name) will be off when you reopen KeyPath."))
            }
            let previous = await installedPackTracker.record(for: pack.id)
            let record: InstalledPackRecord?
            if enabled {
                let next = InstalledPackRecord(packID: pack.id, version: pack.version, installedAt: Date(),
                                               quickSettingValues: quickSettingValues ?? previous?.quickSettingValues ?? [:])
                do { try await manager.configurationService.commitPackRecord(.init(tracker: installedPackTracker, record: next), mutationPermit: permit) }
                catch {
                    guard await restoreInstallRecord(
                        previous, packID: pack.id, manager: manager, installedPackTracker: installedPackTracker, permit: permit
                    ) else {
                        throw InstallError.saveFailed("visual-only installed-pack record could not be saved and the previous state could not be fully restored")
                    }
                    throw error
                }
                record = next
            } else {
                try await manager.configurationService.commitPackRecord(.init(tracker: installedPackTracker, removing: pack.id), mutationPermit: permit)
                record = nil
            }
            // Settle the capability only after its record commits, before releasing admission.
            if installedPackTracker === InstalledPackTracker.shared, pack.id == PackRegistry.keystrokeHistory.id {
                KeystrokeHistoryService.shared.applyPackState(enabled)
            }
            return record
        }
    }

    enum SwitchResult: Equatable {
        case done
        /// Another pack or rule is in the way. The pack's page asks what to do about it.
        case needsPage(packID: String, reason: String)
    }

    /// Turn a pack on from a plain switch, which has no room for a question.
    /// - Parameter needed: Packs to turn on first. All of it is one change, so switching the pack
    ///   off meanwhile comes after the whole of it, and wins.
    func turnOnFromSwitch(_ pack: Pack, turningOnFirst needed: [Pack] = [], manager: RuleCollectionsManager,
                          installedPackTracker: InstalledPackTracker = .shared) async throws -> SwitchResult
    {
        try await manager.withStagedRuleMutation { @MainActor [self] permit in
            for pack in needed + [pack] {
                let result = try await turnOn(pack, manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit)
                if result != .done { return result }
            }
            return .done
        }
    }

    private func turnOn(_ pack: Pack, manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker,
                        mutationPermit: ConfigurationOperationGate.Permit) async throws -> SwitchResult
    {
        do {
            _ = try await install(pack, manager: manager, installedPackTracker: installedPackTracker,
                                  mutationPermit: mutationPermit, admission: .checked)
            return .done
        } catch let error as InstallError {
            switch error {
            case .needsReview, .mutuallyExclusive: return .needsPage(packID: pack.id, reason: error.localizedDescription)
            case .noRuleCollectionsManager, .saveFailed, .dependencyMissing: throw error
            }
        }
    }

    /// Repair the existing enabled-collection/missing-record case using persisted
    /// sources under admission. Never turn a failed write into an installed result.
    func reconcileInstallRecord(
        for pack: Pack, manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async throws -> InstalledPackRecord? {
        try await manager.configurationService.operationGate.withOperation(using: mutationPermit) { @MainActor permit in
            guard let installed = try await self.recoverForTurningOff(manager: manager, tracker: installedPackTracker, permit: permit) else {
                // Nothing can be saved, but the page must still show that the pack is on, to turn it off.
                guard await installedPackTracker.packsOn().contains(pack.id) else { return nil }
                return await installedPackTracker.record(for: pack.id) ?? InstalledPackRecord(packID: pack.id, version: pack.version)
            }
            if let existing = await installedPackTracker.record(for: pack.id) { return existing }
            let loaded = await manager.ruleCollectionStore.loadCollectionsDetailed()
            guard !loaded.wasFullReset, loaded.failedCollectionNames.isEmpty else {
                throw InstallError.saveFailed(String(localized: "Rule collections could not be read completely"))
            }
            guard InstalledPackTracker.isOn(pack, byItsRulesIn: loaded.collections, installed: installed) else { return nil }
            let record = InstalledPackRecord(packID: pack.id, version: pack.version, installedAt: Date(), quickSettingValues: [:])
            try await manager.configurationService.commitPackRecord(.init(tracker: installedPackTracker, record: record), mutationPermit: permit)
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
        let managedPackIDsToDisable = PackPlan(pack).packsTurnedOff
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
            let installed = try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            // Even a confirmed replacement must restore the old owner's snapshot
            // before the next system pack can capture its own baseline.
            let owners = PackDependencyChecker.overlappingSystemPacks(for: pack, installed: installed)
            if !owners.isEmpty {
                throw InstallError.mutuallyExclusive(conflicts: owners.map { (id: $0.id, name: $0.name) })
            }
            AppLogger.shared.log(
                "📦 [PackInstaller] Installing pack '\(pack.name)' (id=\(pack.id), v\(pack.version))"
            )

            let before = manager.snapshotRuleState()
            let configDirectory = URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true)
            let previousRecord = await installedPackTracker.record(for: pack.id)
            let allReplacements = replacedPackIDs.union(packsToRemove)
            var committed = false
            defer {
                if committed {
                    for id in packsToRemove {
                        if let removed = PackRegistry.pack(id: id), removed.isSystemPack {
                            removeManagedSnapshot(for: removed, configDirectory: configDirectory)
                        }
                    }
                } else {
                    restorePreparedRuleState(before, manager: manager)
                }
            }

            var requestedCollections = PackPlan(pack).turningOn(in: manager.ruleCollections,
                                                                associatedCollectionConfiguration: collectionConfiguration)
            var reviewedCollections = PackPlan(pack).omitting(bindingsToSkip, from: requestedCollections)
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
                let proposed = PackPlan(pack).turningOn(in: manager.ruleCollections,
                                                        associatedCollectionConfiguration: collectionConfiguration)
                { managed, current, _ in
                    PackPlan.reviewedManagedSetting(managedSettingDecisions[managed.collectionID], for: current) ?? true
                }
                let reviewed = PackPlan(pack).omitting(bindingsToSkip, from: proposed)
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
            if !packsToRemove.isEmpty {
                let retained = try await stateAfterRemovingPacks(
                    packsToRemove, manager: manager, tracker: installedPackTracker,
                    configDirectory: configDirectory
                )
                let replacementCollections = PackPlan(pack).turningOn(in: retained.collections, associatedCollectionConfiguration: collectionConfiguration)
                reviewedCollections = PackPlan(pack).omitting(bindingsToSkip, from: replacementCollections)
                if !pack.isSystemPack {
                    let remaining = await admissionPreview(
                        for: pack, manager: manager, installedPackTracker: installedPackTracker,
                        proposedCollections: reviewedCollections, proposedRules: retained.customRules,
                        ignoringCollections: additionalCollectionIDsToDisable, ignoringRules: rulesToDisable,
                        ignoringPacks: allReplacements, quickSettings: resolvedSettings, skippingRuleInputs: skippedRuleInputs
                    )
                    if remaining.requiresConfirmation {
                        let current = await admissionPreview(
                            for: pack, manager: manager, installedPackTracker: installedPackTracker,
                            proposedCollections: requestedCollections, quickSettings: resolvedSettings
                        )
                        throw InstallError.needsReview(PackInstallPreview(
                            packID: pack.id,
                            items: current.items + remaining.items.filter { item in
                                !current.items.contains { $0.presentation == item.presentation }
                            },
                            replacement: current.replacement,
                            disableOptions: current.disableOptions + remaining.disableOptions.filter { option in
                                !current.disableOptions.contains { $0.subject == option.subject }
                            },
                            removeOptions: current.removeOptions
                        ))
                    }
                }
                requestedCollections = replacementCollections
                restorePreparedRuleState(retained, manager: manager)
            }
            // Visual-only packs (e.g. KindaVim Mode Display) don't touch the
            // kanata config at all — install just persists the tracker record
            // so other parts of the app (overlay, mode monitor) can react to
            // "this pack is active". No collection toggle, no reload.
            if pack.visualOnly {
                if !packsToRemove.isEmpty {
                    let record = InstalledPackRecord(packID: pack.id, version: pack.version, quickSettingValues: resolvedSettings)
                    try await commitPreparedPackRules(
                        manager: manager, snapshot: before,
                        record: .init(tracker: installedPackTracker, record: record, replacing: allReplacements),
                        skipReload: skipFinalReload, reloadHandler: reloadHandler, permit: permit
                    )
                    committed = true
                    return record
                }
                guard let record = try await setVisualPackEnabled(pack, enabled: true, quickSettingValues: resolvedSettings,
                                                                  manager: manager, installedPackTracker: installedPackTracker,
                                                                  mutationPermit: permit)
                else { throw InstallError.saveFailed("Visual pack activation returned no installed record") }
                committed = true
                return record
            }

            // The pre-install snapshot travels inside the journaled record.
            if let previewedSystemCollections {
                let kept = previousRecord.flatMap { Self.keptSnapshot(for: pack, record: $0, configDirectory: configDirectory) }
                let managedSnapshot = try PackPlan(pack).snapshot(of: manager.ruleCollections, keeping: kept)
                var decisions = managedSettingDecisions
                var undecided: [(ManagedCollectionDefault, RuleCollection, RuleCollectionConfiguration?)] = []
                _ = PackPlan(pack).turningOn(in: manager.ruleCollections, associatedCollectionConfiguration: collectionConfiguration) {
                    if PackPlan.reviewedManagedSetting(decisions[$0.collectionID], for: $1) == nil { undecided.append(($0, $1, $2)) }
                    return true
                }
                var answers: [UUID: Bool] = [:]
                for (managed, current, catalogConfiguration) in undecided {
                    let useRecommended = try await shouldApplyManagedDefault(
                        managed, to: current, catalogConfiguration: catalogConfiguration, packName: pack.name,
                        policy: managedDefaultPolicy
                    )
                    answers[managed.collectionID] = useRecommended
                    decisions[managed.collectionID] = .init(previousConfiguration: current.configuration, useRecommended: useRecommended)
                }
                let proposed = PackPlan(pack).turningOn(in: manager.ruleCollections,
                                                        associatedCollectionConfiguration: collectionConfiguration)
                { managed, current, _ in
                    answers[managed.collectionID] ?? PackPlan.reviewedManagedSetting(decisions[managed.collectionID], for: current) ?? true
                }
                let reviewed = PackPlan(pack).omitting(bindingsToSkip, from: proposed)
                if reviewed != previewedSystemCollections || !packsToRemove.isEmpty {
                    try await checkSystemPackConflicts(
                        for: pack, admission: admission, manager: manager, tracker: installedPackTracker,
                        proposedCollections: proposed, disablingCollections: additionalCollectionIDsToDisable,
                        disablingRules: rulesToDisable, skippingBindings: bindingsToSkip,
                        removingPacks: packsToRemove, managedSettingDecisions: decisions
                    )
                }
                manager.ruleCollections = PackPlan.turningOff(additionalCollectionIDsToDisable, in: reviewed)
                manager.customRules = PackPlan.turningOff(rulesToDisable, in: manager.customRules)
                var record = InstalledPackRecord(packID: pack.id, version: pack.version,
                                                 installedAt: Date(), quickSettingValues: resolvedSettings,
                                                 managedCollectionSnapshot: managedSnapshot)
                record.skippedCollectionBindings = PackPlan(pack).skippedCollectionBindings(
                    bindingsToSkip, in: proposed, previous: previousRecord
                )
                manager.refreshLayerIndicatorState()
                try await commitPreparedPackRules(manager: manager, snapshot: before,
                                                  record: .init(tracker: installedPackTracker, record: record, replacing: allReplacements),
                                                  skipReload: skipFinalReload, reloadHandler: reloadHandler, permit: permit)
                AppLogger.shared.log("✅ [PackInstaller] Installed system pack '\(pack.name)'")
                committed = true
                return record
            }

            if !rulesToDisable.isEmpty {
                manager.customRules = PackPlan.turningOff(rulesToDisable, in: manager.customRules)
            }

            // Commit the collection and installation record as one revision.
            if let collectionID = pack.associatedCollectionID {
                let reviewed = reviewedCollections.first { $0.id == collectionID }
                var record = InstalledPackRecord(
                    packID: pack.id, version: pack.version,
                    installedAt: Date(), quickSettingValues: resolvedSettings
                )
                record.skippedCollectionBindings = PackPlan(pack).skippedCollectionBindings(
                    bindingsToSkip, in: requestedCollections, previous: previousRecord
                )
                let result = await manager.toggleCollectionResult(
                    id: collectionID,
                    isEnabled: true,
                    autoResolveConflicts: autoResolveCollectionConflicts && allReplacements.isEmpty,
                    bypassOwnershipCheck: true,
                    configurationOverride: bindingsToSkip.isEmpty ? collectionConfiguration : reviewed?.configuration,
                    mappingsOverride: bindingsToSkip.isEmpty ? nil : reviewed?.mappings,
                    additionalCollectionIDsToDisable: additionalCollectionIDsToDisable,
                    skipReload: skipFinalReload,
                    reloadHandler: reloadHandler,
                    packRecord: .init(tracker: installedPackTracker, record: record, replacing: allReplacements),
                    mutationPermit: permit
                )
                guard result.success else {
                    if let cancellation = result.error as? CancellationError { throw cancellation }
                    throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not enable associated rule collection")
                }
                AppLogger.shared.log(
                    "✅ [PackInstaller] Installed pack '\(pack.name)' via collection toggle (id=\(collectionID))"
                )
                committed = true
                return record
            }

            // Prepare the entire custom-rule pack before writing. The metadata and
            // all rules remain one recoverable revision through runtime application.
            let rules = pack.renderBindings(quickSettings: resolvedSettings).filter { !skippedRuleInputs.contains($0.input) }
            for (index, rule) in rules.enumerated() {
                guard await manager.updateCustomRuleInMemory(rule, mutationPermit: permit) else {
                    throw InstallError.saveFailed("rule \(index + 1) of \(rules.count) could not be prepared")
                }
            }
            var record = InstalledPackRecord(packID: pack.id, version: pack.version,
                                             installedAt: Date(), quickSettingValues: resolvedSettings)
            if !skippedRuleInputs.isEmpty { record.skippedRuleInputs = skippedRuleInputs.sorted() }
            try await commitPreparedPackRules(manager: manager, snapshot: before,
                                              record: .init(tracker: installedPackTracker, record: record, replacing: allReplacements),
                                              skipReload: skipFinalReload, reloadHandler: reloadHandler, permit: permit)

            AppLogger.shared.log(
                "✅ [PackInstaller] Installed pack '\(pack.name)': \(rules.count) binding(s)"
            )
            committed = true
            return record
        }
    }

    /// Uninstall a pack. Removes every `CustomRule` tagged with this pack's
    /// id, regenerates the config, and drops the install record. Returns something the person
    /// should know although the pack is off, for whoever asked to show.
    @discardableResult
    func uninstall(
        packID: String,
        manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async throws -> String? {
        try await manager.withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
            // With a damaged list no record can change, but the rules can still be turned off.
            let listIsReadable = try await recoverForTurningOff(manager: manager, tracker: installedPackTracker, permit: permit) != nil
            let removal = listIsReadable ? InstalledPackTracker.RecordChange(tracker: installedPackTracker, removing: packID) : nil
            AppLogger.shared.log("📦 [PackInstaller] Uninstalling pack '\(packID)'")

            // Visual-only packs just clear the tracker record; no kanata
            // changes to revert.
            if let pack = PackRegistry.pack(id: packID), pack.visualOnly {
                try await setVisualPackEnabled(pack, enabled: false, manager: manager,
                                               installedPackTracker: installedPackTracker, mutationPermit: permit)
                return nil
            }

            if let pack = PackRegistry.pack(id: packID), pack.isSystemPack {
                let before = manager.snapshotRuleState()
                let installed = await installedPackTracker.record(for: packID)
                let configDirectory = URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true)
                do {
                    var collections = before.collections
                    // The settings a pack replaced are kept with its record, so they can go with the list.
                    let lost = try !listIsReadable && Self.replacedSettings(
                        of: pack, recorded: installed?.managedCollectionSnapshot, configDirectory: configDirectory
                    ) == nil
                    let didRestore = try await restoreOrKeepOnUninstall(
                        pack: pack, collections: &collections, configDirectory: configDirectory,
                        installedSnapshot: installed?.managedCollectionSnapshot
                    )
                    PackPlan.restoreSkippedBindings(from: installed, in: &collections)
                    if let collectionID = pack.associatedCollectionID {
                        collections = PackPlan.turningOff([collectionID], in: collections)
                    }
                    manager.ruleCollections = collections
                    manager.refreshLayerIndicatorState()
                    let candidate = manager.snapshotRuleState()
                    var result = await savePreparedPackRules(manager: manager, snapshot: before, record: removal, permit: permit)
                    // Preserve the existing known-conflict fallback, but only for
                    // generation conflicts, never for runtime or file failures.
                    if !result.success, didRestore,
                       let error = result.error as? KeyPathError,
                       case .configuration(.mappingConflicts) = error
                    {
                        restorePreparedRuleState(candidate, manager: manager)
                        let withoutConflicts = PackPlan(pack).leavingReplacedRulesOff(in: manager.ruleCollections)
                        if withoutConflicts != manager.ruleCollections {
                            AppLogger.shared.log("⚠️ [PackInstaller] Leaving the rules '\(packID)' replaced off: the restored settings conflict")
                            manager.ruleCollections = withoutConflicts
                            result = await savePreparedPackRules(manager: manager, snapshot: before, record: removal, permit: permit)
                        }
                    }
                    guard result.success else {
                        throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not apply managed collection restore")
                    }
                    removeManagedSnapshot(for: pack, configDirectory: configDirectory)
                    AppLogger.shared.log("✅ [PackInstaller] Uninstalled system pack '\(packID)' (restored=\(didRestore))")
                    return lost ? Self.lostSettingsNotice(pack) : nil
                } catch {
                    restorePreparedRuleState(before, manager: manager)
                    throw error
                }
                return nil
            }

            // Collection-backed packs uninstall by disabling the associated
            // built-in collection; they don't have their own CustomRules to
            // remove.
            if let pack = PackRegistry.pack(id: packID),
               let collectionID = pack.associatedCollectionID
            {
                let installed = await installedPackTracker.record(for: packID)
                var collections = manager.ruleCollections
                PackPlan.restoreSkippedBindings(from: installed, in: &collections)
                let restored = collections.first { $0.id == collectionID }
                try await turnOffCollection(collectionID, restoring: restored, manager: manager,
                                            packRecord: removal, permit: permit)
                AppLogger.shared.log(
                    "✅ [PackInstaller] Uninstalled pack '\(packID)' via collection toggle off (id=\(collectionID))"
                )
                return nil
            }

            let snapshot = manager.snapshotRuleState()
            let packRules = snapshot.customRules.filter { $0.packSource == packID }
            guard !packRules.isEmpty else {
                if let removal { try await manager.configurationService.commitPackRecord(removal, mutationPermit: permit) }
                return nil
            }
            manager.customRules.removeAll { $0.packSource == packID }
            try await commitPreparedPackRules(manager: manager, snapshot: snapshot,
                                              record: removal,
                                              permit: permit)

            AppLogger.shared.log(
                "✅ [PackInstaller] Uninstalled pack '\(packID)': removed \(packRules.count) rule(s)"
            )
            return nil
        }
    }

    private func turnOffCollection(
        _ id: UUID, restoring restored: RuleCollection? = nil, manager: RuleCollectionsManager,
        packRecord: InstalledPackTracker.RecordChange?, permit: ConfigurationOperationGate.Permit
    ) async throws {
        let result = await manager.toggleCollectionResult(
            id: id, isEnabled: false, bypassOwnershipCheck: true,
            configurationOverride: restored?.configuration, mappingsOverride: restored?.mappings,
            packRecord: packRecord, mutationPermit: permit
        )
        guard result.success else {
            if let cancellation = result.error as? CancellationError { throw cancellation }
            throw InstallError.saveFailed(result.error?.localizedDescription ?? "could not disable associated rule collection")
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
            guard var rule = snapshot.first(where: {
                $0.packSource == packID && $0.isForKey(input)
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
                try await manager.configurationService.commitPackRecord(.init(tracker: installedPackTracker, record: record), mutationPermit: permit)
            }

            AppLogger.shared.log(
                "✅ [PackInstaller] Updated quick settings for '\(pack.name)': \(resolved)"
            )
        }
    }

    /// One application/recovery boundary for prepared pack rule mutations.
    private func commitPreparedPackRules(
        manager: RuleCollectionsManager, snapshot: RuleCollectionsManager.RuleStateSnapshot,
        record: InstalledPackTracker.RecordChange?, skipReload: Bool = false,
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
        record: InstalledPackTracker.RecordChange?, skipReload: Bool = false,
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
    /// The packs that are on. A system pack counts while it has a record: it owns other
    /// packs' rules until it is removed, even with its own rules off.
    private func packsThatCanClash(_ tracker: InstalledPackTracker) async -> Set<String> {
        let recorded = await tracker.allInstalled().map(\.packID)
        return await tracker.packsOn().union(recorded.filter { PackRegistry.pack(id: $0)?.isSystemPack == true })
    }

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
        let installed = await packsThatCanClash(installedPackTracker)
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
        proposedRules: [CustomRule]? = nil,
        ignoringCollections: Set<UUID> = [], ignoringRules: Set<UUID> = [], ignoringPacks: Set<String> = [],
        quickSettings: [String: Int] = [:], skippingRuleInputs: Set<String> = [], removingPacks: Set<String> = [],
        profile: BackendCapabilityProfile = .shared,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) async -> PackInstallPreview {
        let projected = proposedCollections ?? PackPlan(pack).turningOn(in: manager.ruleCollections)
        var collections = projected.filter { !manager.isNeovimAppScopedReference($0) }
        let ownCollectionIDs = Set(pack.managedCollectionIDs)
        let inactivePackIDs = ignoringPacks.union(PackPlan(pack).packsTurnedOff).union(removingPacks)
        var installed = await packsThatCanClash(installedPackTracker).subtracting(inactivePackIDs)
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
        collections = PackPlan.turningOff(disabling, in: collections)
        let retainedRules = (proposedRules ?? manager.customRules).filter { rule in
            guard let source = rule.packSource else { return true }
            return !removingPacks.contains(source)
        }
        var rules = PackPlan.turningOff(ignoringRules, in: retainedRules)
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
            let skips = PackPlan.skipOptions(for: verdict, incomingRules: incomingRules,
                                             incomingCollections: collections.filter { ownCollectionIDs.contains($0.id) })
            return PackInstallPreview.Item(severity: verdict.severity, presentation: presentation, skipOptions: skips)
        }
        return PackInstallPreview(packID: pack.id, items: items, replacement: replacement,
                                  disableOptions: disable, removeOptions: remove)
    }

    // MARK: - Helpers

    private func stateAfterRemovingPacks(
        _ packIDs: Set<String>, manager: RuleCollectionsManager, tracker: InstalledPackTracker,
        configDirectory: URL
    ) async throws -> RuleCollectionsManager.RuleStateSnapshot {
        var state = manager.snapshotRuleState()
        for id in packIDs.sorted() {
            let pack = PackRegistry.pack(id: id)
            if pack?.visualOnly == true { continue }
            let installed = await tracker.record(for: id)
            if let pack, pack.isSystemPack {
                try await restoreOrKeepOnUninstall(
                    pack: pack, collections: &state.collections, configDirectory: configDirectory,
                    installedSnapshot: installed?.managedCollectionSnapshot
                )
            } else if let collectionID = pack?.associatedCollectionID,
                      let collection = state.collections.first(where: { $0.id == collectionID }),
                      await !(manager.confirmedDisableOfProvider(id: collectionID, name: collection.name))
            {
                throw CancellationError()
            }
            PackPlan.restoreSkippedBindings(from: installed, in: &state.collections)
            if let collectionID = pack?.associatedCollectionID {
                state.collections = PackPlan.turningOff([collectionID], in: state.collections)
            } else if pack?.isSystemPack != true {
                state.customRules.removeAll { $0.packSource == id }
            }
        }
        return state
    }

    private func restoreInstallRecord(
        _ previousRecord: InstalledPackRecord?,
        packID: String,
        manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker,
        permit: ConfigurationOperationGate.Permit
    ) async -> Bool {
        let change: InstalledPackTracker.RecordChange = if let previousRecord {
            .init(tracker: installedPackTracker, record: previousRecord)
        } else {
            .init(tracker: installedPackTracker, removing: packID)
        }
        do {
            try await manager.configurationService.commitPackRecord(change, mutationPermit: permit)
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
        let reviewed = PackPlan(pack).omitting(skippingBindings, from: proposedCollections)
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

    /// The settings an installed pack replaced, from its record or an older version's file.
    static func keptSnapshot(for pack: Pack, record: InstalledPackRecord, configDirectory: URL) -> PackCollectionSnapshot? {
        var kept = record.managedCollectionSnapshot ?? PackCollectionSnapshot.load(for: pack.id, configDirectory: configDirectory)
        if kept == nil, pack.id == PackRegistry.vallackSystem.id {
            kept = PackCollectionSnapshot.loadLegacyVallack(configDirectory: configDirectory)
        }
        return kept?.packID == pack.id ? kept : nil
    }

    private func shouldApplyManagedDefault(
        _ managed: ManagedCollectionDefault,
        to existingCollection: RuleCollection,
        catalogConfiguration: RuleCollectionConfiguration?,
        packName: String,
        policy: ManagedDefaultInstallPolicy
    ) async throws -> Bool {
        guard policy == .promptWhenCustomized,
              PackPlan.needsSettingsChoice(managed, current: existingCollection, catalogConfiguration: catalogConfiguration),
              let recommended = managed.defaultConfiguration
        else {
            return true
        }

        if let applyManagedDefault { return applyManagedDefault() }

        let diffs = RuleCollectionConfiguration.diffSettings(
            current: existingCollection.configuration,
            proposed: recommended
        )

        return try await PackSettingsPrompts.useRecommended(
            packName: packName, collectionName: managed.displayName, diffs: diffs
        )
    }

    private static func replacedSettings(
        of pack: Pack, recorded: PackCollectionSnapshot?, configDirectory: URL
    ) throws -> PackCollectionSnapshot? {
        if let found = try recorded ?? PackCollectionSnapshot.loadForMutation(for: pack.id, configDirectory: configDirectory) { return found }
        guard pack.id == PackRegistry.vallackSystem.id else { return nil }
        return try PackCollectionSnapshot.loadLegacyVallackForMutation(configDirectory: configDirectory)
    }

    static func lostSettingsNotice(_ pack: Pack) -> String {
        String(localized: "The list of installed packs is damaged, so the settings \(pack.name) replaced can't be brought back.")
    }

    /// Check the same snapshot and choices as uninstall, on a local copy. Returns what uninstall would.
    func previewManagedRemoval(
        pack: Pack, manager: RuleCollectionsManager, installed: InstalledPackRecord?, listIsReadable: Bool
    ) async throws -> String? {
        let configDirectory = URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true)
        let lost = try !listIsReadable && Self.replacedSettings(
            of: pack, recorded: installed?.managedCollectionSnapshot, configDirectory: configDirectory
        ) == nil
        var copy = manager.ruleCollections
        try await restoreOrKeepOnUninstall(
            pack: pack, collections: &copy,
            configDirectory: configDirectory,
            installedSnapshot: installed?.managedCollectionSnapshot
        )
        return lost ? Self.lostSettingsNotice(pack) : nil
    }

    @discardableResult
    private func restoreOrKeepOnUninstall(
        pack: Pack,
        collections: inout [RuleCollection],
        configDirectory: URL,
        installedSnapshot: PackCollectionSnapshot?
    ) async throws -> Bool {
        guard let snapshot = try Self.replacedSettings(of: pack, recorded: installedSnapshot, configDirectory: configDirectory) else {
            AppLogger.shared.log("⚠️ [PackInstaller] No snapshot found for '\(pack.id)' — skipping restore")
            return false
        }
        let plan = PackPlan(pack)
        guard let previous = try plan.previousSettings(snapshot) else {
            throw InstallError.saveFailed(String(localized: "Saved settings do not match this pack; no changes were made"))
        }

        let shouldRestore: Bool = if !plan.wasChanged(since: snapshot, in: collections) {
            true
        } else if let restoreManagedDefaults {
            try restoreManagedDefaults(pack.name)
        } else {
            try await PackSettingsPrompts.restorePrevious(
                packName: pack.name, diffs: PackPlan.differences(from: collections, to: previous)
            )
        }

        if shouldRestore { collections = PackPlan.restoring(previous, in: collections) }

        AppLogger.shared.log("📦 [PackInstaller] Uninstall restore for '\(pack.id)': restored=\(shouldRestore)")
        return shouldRestore
    }

    private func removeManagedSnapshot(for pack: Pack, configDirectory: URL) {
        PackCollectionSnapshot.remove(for: pack.id, configDirectory: configDirectory)
        if pack.id == "com.keypath.pack.vallack-system" {
            PackCollectionSnapshot.removeLegacyVallack(configDirectory: configDirectory)
        }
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
