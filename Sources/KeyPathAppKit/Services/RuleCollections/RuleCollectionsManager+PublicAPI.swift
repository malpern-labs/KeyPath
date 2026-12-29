import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

extension RuleCollectionsManager {
    // MARK: - Public API

    // MARK: - Catalog updates

    /// Return catalog changes that would alter a persisted collection. The
    /// proposed version retains supported per-user selections through
    /// `upgradedCollection(from:)`; it does not silently replace the local one.
    func catalogUpdatePreviews() -> [CatalogUpdatePreview] {
        let catalog = RuleCollectionCatalog()
        return ruleCollections.compactMap { existing in
            let proposed = catalog.upgradedCollection(from: existing)
            guard proposed != existing else { return nil }
            let changes = CatalogRuleChange.compare(existing, proposed)
            guard !changes.isEmpty else { return nil }
            let conflict = conflictInfo(for: proposed)
            let conflictDescription = conflict.map {
                String(localized: "Conflicts with \($0.displayName) on \($0.keys.sorted().joined(separator: ", "))")
            }

            return CatalogUpdatePreview(
                existing: existing,
                proposed: proposed,
                changes: changes,
                conflictDescription: conflictDescription,
                isPackManaged: existing.owningPackID != nil
            )
        }
    }

    /// Re-check a selected batch against its final in-memory shape. Per-row
    /// previews are useful for review, but two individually safe catalog
    /// changes can still collide once both replacements are staged.
    func combinedCatalogUpdateConflict(in previews: [CatalogUpdatePreview]) -> RuleConflictInfo? {
        let snapshot = ruleCollections
        defer {
            ruleCollections = snapshot
            refreshLayerIndicatorState()
        }

        for preview in previews {
            guard let index = ruleCollections.firstIndex(where: { $0.id == preview.id }) else { continue }
            ruleCollections[index] = preview.proposed
        }

        for preview in previews {
            guard let candidate = ruleCollections.first(where: { $0.id == preview.id }),
                  let conflict = conflictInfo(for: candidate)
            else { continue }
            return conflict
        }
        return nil
    }

    /// Apply explicitly selected, conflict-free catalog updates in one durable
    /// mutation. Pack-owned entries remain under their pack's ownership and are
    /// never changed here. A backup is created before the mutation so the user
    /// can always restore their prior local version.
    func applyCatalogUpdates(ids: Set<UUID>, reviewed: CatalogUpdatePreview? = nil) async -> CatalogUpdateApplicationResult {
        guard !ids.isEmpty else {
            return CatalogUpdateApplicationResult(
                saveResult: .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "No catalog updates were selected.")]))),
                backupPath: nil,
                appliedCollectionIDs: []
            )
        }

        do {
            return try await withStagedRuleMutation { @MainActor [self] permit in
                try await recoverRuleState(mutationPermit: permit)
                let previews = catalogUpdatePreviews().filter { ids.contains($0.id) }
                guard previews.count == ids.count else {
                    return CatalogUpdateApplicationResult(
                        saveResult: .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "One or more catalog updates are no longer available.")]))),
                        backupPath: nil,
                        appliedCollectionIDs: []
                    )
                }
                if let reviewed, previews != [reviewed] {
                    return CatalogUpdateApplicationResult(
                        saveResult: .failure(KeyPathError.configuration(.validationFailed(errors: [
                            String(localized: "This rule changed while you were reviewing it. Close and reopen the review to see the latest changes.")
                        ]))),
                        backupPath: nil,
                        appliedCollectionIDs: []
                    )
                }
                guard previews.allSatisfy(\.canApply) else {
                    return CatalogUpdateApplicationResult(
                        saveResult: .failure(KeyPathError
                            .configuration(
                                .validationFailed(errors: [String(localized: "Catalog updates with pack ownership or mapping conflicts must be kept or resolved outside this update flow.")])
                            )),
                        backupPath: nil,
                        appliedCollectionIDs: []
                    )
                }

                if let conflict = combinedCatalogUpdateConflict(in: previews) {
                    return CatalogUpdateApplicationResult(
                        saveResult: .failure(KeyPathError.configuration(.validationFailed(errors: [
                            String(
                                localized: "Selected catalog updates conflict with \(conflict.displayName) on \(conflict.keys.sorted().joined(separator: ", ")). Keep Mine or apply a smaller, conflict-free selection."
                            )
                        ]))),
                        backupPath: nil,
                        appliedCollectionIDs: []
                    )
                }

                let backupPath = try await ruleCollectionStore.backupForCatalogUpdate()
                let snapshot = snapshotRuleState()
                for preview in previews {
                    guard let index = ruleCollections.firstIndex(where: { $0.id == preview.id }) else { continue }
                    ruleCollections[index] = preview.proposed
                }
                refreshLayerIndicatorState()
                let saveResult = await commitRuleMutationResult(
                    snapshot: snapshot,
                    failureContext: "catalog updates",
                    mutationPermit: permit
                )
                return CatalogUpdateApplicationResult(
                    saveResult: saveResult,
                    backupPath: backupPath,
                    appliedCollectionIDs: saveResult.success ? ids : []
                )
            }
        } catch {
            return CatalogUpdateApplicationResult(
                saveResult: .failure(error),
                backupPath: nil,
                appliedCollectionIDs: []
            )
        }
    }

    /// Get all enabled mappings from collections and custom rules
    func enabledMappings() -> [KeyMapping] {
        ruleCollections.enabledMappings() + customRules.enabledMappings()
    }

    /// Replace all rule collections
    func replaceCollections(_ collections: [RuleCollection]) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            let leaderSnapshot = snapshotLeaderPreference()
            ruleCollections = RuleCollectionDeduplicator.dedupe(collections)
            dedupeRuleCollectionsInPlace()
            refreshLayerIndicatorState()
            let didReconcileLeader = reconcileLeaderKeyFromCollection()
            await commitRuleMutation(snapshot: snapshot, failureContext: "rule collections",
                                     leaderPreferenceBefore: didReconcileLeader ? leaderSnapshot : nil, mutationPermit: permit)
        }
    }

    /// Toggle a rule collection on/off.
    ///
    /// `configurationOverride` lets a catalog surface apply an explicit
    /// user selection in the same save/reload transaction as enabling the
    /// collection. It is intentionally optional so existing callers retain
    /// their current configuration.
    /// `additionalCollectionIDsToDisable` stages related catalog collections
    /// in the same transaction. It is used when activating one managed pack
    /// replaces an untouched, not-yet-installed catalog experience.
    /// `skipReload` lets a higher-level transaction validate the resulting
    /// live reload itself without triggering a duplicate cooldown-blocked
    /// attempt. The configuration is still validated and persisted.
    /// - Returns: `true` if the toggle was applied successfully, `false` if validation failed and state was rolled back
    @discardableResult
    func toggleCollection(
        id: UUID,
        isEnabled: Bool,
        autoResolveConflicts: Bool = false,
        bypassOwnershipCheck: Bool = false,
        configurationOverride: RuleCollectionConfiguration? = nil,
        additionalCollectionIDsToDisable: Set<UUID> = [],
        skipReload: Bool = false,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async -> Bool {
        await toggleCollectionResult(id: id, isEnabled: isEnabled, autoResolveConflicts: autoResolveConflicts,
                                     bypassOwnershipCheck: bypassOwnershipCheck, configurationOverride: configurationOverride,
                                     additionalCollectionIDsToDisable: additionalCollectionIDsToDisable, skipReload: skipReload,
                                     mutationPermit: mutationPermit).success
    }

    @discardableResult
    func toggleCollectionResult(
        id: UUID,
        isEnabled: Bool,
        autoResolveConflicts: Bool = false,
        bypassOwnershipCheck: Bool = false,
        proposed: RuleCollection? = nil,
        configurationOverride: RuleCollectionConfiguration? = nil,
        mappingsOverride: [KeyMapping]? = nil,
        additionalCollectionIDsToDisable: Set<UUID> = [],
        skipReload: Bool = false,
        reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
        packRecord: InstalledPackTracker.RecordChange? = nil,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async -> SaveResult {
        do {
            return try await withStagedRuleMutation(using: mutationPermit) { @MainActor [self] permit in
                AppLogger.shared.log("🔀 [RuleCollections] toggleCollection called: id=\(id), isEnabled=\(isEnabled)")

                try await recoverRuleState(mutationPermit: permit)
                let snapshot = snapshotRuleState()
                if !bypassOwnershipCheck {
                    if let owner = await installedPackTracker.packManagingCollection(id) {
                        AppLogger.shared.log(
                            "🔒 [RuleCollections] Toggle blocked: collection \(id) is managed by pack '\(owner.packName)'"
                        )
                        return .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "Collection is managed by \(owner.packName); change it through that pack.")])))
                    }
                }

                let leaderPreferenceSnapshot = snapshotLeaderPreference()

                let catalogMatch = RuleCollectionCatalog().defaultCollections().first { $0.id == id }
                AppLogger.shared.log("🔀 [RuleCollections] catalogMatch=\(catalogMatch?.name ?? "nil")")
                guard var candidate = proposed ?? ruleCollections.first(where: { $0.id == id }) ?? catalogMatch else {
                    return .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "No matching collection was found.")])))
                }
                candidate.isEnabled = isEnabled
                if let configurationOverride {
                    candidate.configuration = configurationOverride
                }
                if let mappingsOverride {
                    candidate.mappings = mappingsOverride
                }
                // A deliberate install supersedes the temporary enablement from
                // Caps Word. Merely opening the pack only reconciles its record.
                if isEnabled, id == RuleCollectionIdentifier.capsLockRemap,
                   packRecord?.record?.packID == PackRegistry.capsLockToEscape.id,
                   var options = candidate.configuration.tapHoldPickerConfig?.capsWord,
                   options.tapRestoration?.wasEnabled == false
                {
                    options.tapRestoration?.wasEnabled = true
                    candidate.configuration.updateCapsWordOptions(options)
                }

                if !isEnabled {
                    guard await confirmedDisableOfProvider(
                        id: candidate.id,
                        name: candidate.name
                    ) else {
                        return .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "Disabling \(candidate.name) was declined.")])))
                    }
                }

                // Ensure home row mods config exists if this is a home row mods collection.
                if candidate.displayStyle == .homeRowMods,
                   case .homeRowMods = candidate.configuration
                {
                    // Already configured.
                } else if candidate.displayStyle == .homeRowMods {
                    candidate.configuration = .homeRowMods(HomeRowModsConfig())
                }

                // The pack's page shows these chords, so turning it on has to give them.
                if isEnabled, candidate.configuration.chordGroupsConfig?.groups.isEmpty == true {
                    candidate.configuration.updateChordGroupsConfig(.benVallackPreset)
                }

                if isEnabled, let onPrerequisiteSetup {
                    let missing = prerequisites(for: candidate, disablingCollectionIDs: additionalCollectionIDsToDisable)
                    if !missing.isEmpty {
                        let context = prerequisiteResolutionContext(operation: .enable, candidate: candidate, prerequisites: missing)
                        let setupCandidate = candidate
                        return await onPrerequisiteSetup(context) { [self] providerIDs in
                            await applyRuleSetup(candidate: setupCandidate, providerIDs: providerIDs,
                                                 disablingIDs: additionalCollectionIDsToDisable, skipReload: skipReload, reloadHandler: reloadHandler,
                                                 packRecord: packRecord, mutationPermit: permit)
                        }
                    }
                }

                let capsRemapIndex = ruleCollections.firstIndex { $0.id == RuleCollectionIdentifier.capsLockRemap }
                let replacesCapsWord = candidate.turnsOnCapsLockWithBothShifts
                    && capsRemapIndex.map { ruleCollections[$0].configuration.tapHoldPickerConfig?.capsWord?.bothShiftTrigger == true } == true
                if replacesCapsWord {
                    let context = RuleConflictContext(
                        newRule: RuleConflictSourceSnapshot(from: .collection(candidate)),
                        existingRule: RuleConflictSourceSnapshot(
                            name: String(localized: "Caps Word"), icon: "shift",
                            summary: "", mappings: [ConflictMapping(input: "lsft rsft", output: String(localized: "Caps Word"))]
                        ),
                        conflictingKeys: ["lsft rsft"]
                    )
                    guard await onConflictResolution?(context) == .keepNew else {
                        return .failure(KeyPathError.configuration(.validationFailed(errors: [
                            String(localized: "Both Shift keys still trigger Caps Word.")
                        ])))
                    }
                }

                var prerequisiteProviderIDs: [UUID] = []
                if isEnabled {
                    guard let confirmedProviderIDs = await confirmedPrerequisiteProviderIDs(
                        for: candidate,
                        operation: .enable,
                        disablingCollectionIDs: additionalCollectionIDsToDisable
                    ) else {
                        return .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "Required collections were not enabled; \(candidate.name) was left unchanged.")])))
                    }
                    prerequisiteProviderIDs = confirmedProviderIDs

                    if let conflict = conflictInfo(
                        for: candidate,
                        ignoringCollectionIDs: additionalCollectionIDsToDisable
                    ) {
                        if autoResolveConflicts {
                            AppLogger.shared.log(
                                "🔄 [RuleCollections] Auto-resolving conflict: \(candidate.name) wins over \(conflict.displayName) on \(conflict.keys)"
                            )
                            await disableConflicting(conflict.source, regenerate: false)
                        } else {
                            let context = RuleConflictContext(
                                newRule: .collection(candidate),
                                existingRule: conflict.source,
                                conflictingKeys: conflict.keys
                            )

                            AppLogger.shared.log(
                                "⚠️ [RuleCollections] Conflict enabling \(candidate.name) vs \(conflict.displayName) on \(conflict.keys)"
                            )

                            guard let choice = await onConflictResolution?(context) else {
                                return .failure(KeyPathError
                                    .configuration(.validationFailed(errors: [String(localized: "The mapping conflict was not resolved; \(candidate.name) was left unchanged.")])))
                            }

                            switch choice {
                            case .keepNew:
                                await disableConflicting(conflict.source, regenerate: false)
                            case .keepExisting:
                                return .failure(KeyPathError.configuration(.validationFailed(errors: [String(localized: "The existing mapping was kept; \(candidate.name) was not enabled.")])))
                            }
                        }
                    }
                }

                if replacesCapsWord,
                   let index = ruleCollections.firstIndex(where: { $0.id == RuleCollectionIdentifier.capsLockRemap }),
                   var options = ruleCollections[index].configuration.tapHoldPickerConfig?.capsWord
                {
                    options.bothShiftTrigger = false
                    ruleCollections[index].configuration.updateCapsWordOptions(options)
                }

                for index in ruleCollections.indices where
                    additionalCollectionIDsToDisable.contains(ruleCollections[index].id)
                    && ruleCollections[index].id != candidate.id
                {
                    ruleCollections[index].isEnabled = false
                }

                applyPrerequisiteChangeInMemory(
                    candidate: candidate,
                    providerIDs: prerequisiteProviderIDs
                )

                AppLogger.shared.log("🔀 [RuleCollections] After toggle - collections: \(ruleCollections.map { "\($0.name) (enabled: \($0.isEnabled))" }.joined(separator: ", "))")

                let changesLeader = id == RuleCollectionIdentifier.leaderKey
                    || prerequisiteProviderIDs.contains(RuleCollectionIdentifier.leaderKey)
                if changesLeader {
                    stageLeaderSelection()
                }

                let result = await commitRuleMutationResult(snapshot: snapshot, skipReload: skipReload, failureContext: candidate.name,
                                                            leaderPreferenceBefore: changesLeader ? leaderPreferenceSnapshot : nil,
                                                            packRecord: packRecord, reloadHandler: reloadHandler, mutationPermit: permit)
                guard result.success else { return result }

                // Pre-cache icons for collections with app launches (e.g., Vim nav layer)
                if isEnabled, let collection = ruleCollections.first(where: { $0.id == id }) {
                    await warmLayerIconCache(for: collection)
                }
                return result
            }
        } catch {
            if !(error is CancellationError) { onError?(error.localizedDescription) }
            return .failure(error)
        }
    }

    /// Enable multiple collections in a single batch, regenerating config only once.
    /// Used when a mode switch (e.g., home row mods → layers) needs to enable several
    /// layer collections at once without 4 separate save/validate/reload cycles.
    func batchEnableCollections(ids: [UUID]) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            let catalog = RuleCollectionCatalog().defaultCollections()

            for id in ids {
                let catalogMatch = catalog.first { $0.id == id }
                let candidate = ruleCollections.first(where: { $0.id == id }) ?? catalogMatch

                if let index = ruleCollections.firstIndex(where: { $0.id == id }) {
                    ruleCollections[index].isEnabled = true
                } else if var newCollection = candidate {
                    newCollection.isEnabled = true
                    ruleCollections.append(newCollection)
                }
            }

            dedupeRuleCollectionsInPlace()
            refreshLayerIndicatorState()
            _ = await commitRuleMutation(snapshot: snapshot, mutationPermit: permit)
        }
    }

    /// Add or update a rule collection
    @discardableResult
    func addCollection(_ collection: RuleCollection, mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> Bool {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }

            if collection.isEnabled, let conflict = conflictInfo(for: collection) {
                // Show conflict resolution dialog
                let context = RuleConflictContext(
                    newRule: .collection(collection),
                    existingRule: conflict.source,
                    conflictingKeys: conflict.keys
                )

                AppLogger.shared.log(
                    "⚠️ [RuleCollections] Conflict adding \(collection.name) vs \(conflict.displayName) on \(conflict.keys)"
                )

                guard let choice = await onConflictResolution?(context) else {
                    // User cancelled - don't add
                    return false
                }

                switch choice {
                case .keepNew:
                    // Disable the conflicting rule, then proceed with adding this one
                    await disableConflicting(conflict.source, regenerate: false)
                case .keepExisting:
                    // User chose to keep the existing rule - don't add the new one
                    return false
                }
            }

            if let index = ruleCollections.firstIndex(where: { $0.id == collection.id }) {
                ruleCollections[index].isEnabled = true
                ruleCollections[index].summary = collection.summary
                ruleCollections[index].mappings = collection.mappings
                ruleCollections[index].category = collection.category
                ruleCollections[index].icon = collection.icon
            } else {
                ruleCollections.append(collection)
            }
            dedupeRuleCollectionsInPlace()
            refreshLayerIndicatorState()
            return await commitRuleMutation(snapshot: snapshot, mutationPermit: permit)
        }
    }

    /// Remove a rule collection by ID
    func removeCollection(id: UUID) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            ruleCollections.removeAll { $0.id == id }
            refreshLayerIndicatorState()
            if await commitRuleMutation(snapshot: snapshot, mutationPermit: permit) {
                AppLogger.shared.log("🗑️ [RuleCollections] Removed collection: \(id)")
            }
        }
    }

    /// Remove all collections and custom rules for a specific layer
    func removeLayer(_ layerName: String) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            let normalizedName = layerName.lowercased()

            // Remove collections targeting this layer
            let collectionCount = ruleCollections.count
            ruleCollections.removeAll { collection in
                collection.targetLayer.kanataName.lowercased() == normalizedName
            }
            let removedCollections = collectionCount - ruleCollections.count

            // Remove custom rules targeting this layer
            let ruleCount = customRules.count
            customRules.removeAll { rule in
                rule.targetLayer.kanataName.lowercased() == normalizedName
            }
            let removedRules = ruleCount - customRules.count

            refreshLayerIndicatorState()
            guard await commitRuleMutation(snapshot: snapshot, mutationPermit: permit) else { return }

            AppLogger.shared.log("🗑️ [RuleCollections] Removed layer '\(layerName)': \(removedCollections) collections, \(removedRules) rules")
        }
    }

    /// Create a new custom layer with Leader key activator
    @discardableResult
    func createLayer(_ name: String) async -> String? {
        await withRuleMutation(failure: nil) { [self] permit in
            guard !name.isEmpty else { return nil }
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return nil }

            // Sanitize the layer name
            let sanitizedName = name.lowercased()
                .replacingOccurrences(of: " ", with: "_")
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }

            guard !sanitizedName.isEmpty, case .custom = RuleCollectionLayer(kanataName: sanitizedName)
            else { return nil }

            // Check for duplicates by looking at existing collections' target layers
            let existingLayers = Set(ruleCollections.map { $0.targetLayer.kanataName.lowercased() })
            if existingLayers.contains(sanitizedName) {
                return sanitizedName
            }

            // Create a RuleCollection for this layer with Leader key activator
            // Activator: first letter of layer name, from nav layer (Leader → letter)
            let activatorKey = String(sanitizedName.prefix(1))
            let targetLayer = RuleCollectionLayer.custom(sanitizedName)

            let collection = RuleCollection(
                id: UUID(),
                name: sanitizedName.capitalized,
                summary: String(localized: "Custom layer: \(sanitizedName)"),
                category: .custom,
                mappings: [],
                isEnabled: true,
                icon: "square.stack.3d.up",
                tags: ["custom-layer"],
                targetLayer: targetLayer,
                momentaryActivator: MomentaryActivator(
                    input: activatorKey,
                    targetLayer: targetLayer,
                    sourceLayer: .navigation
                ),
                activationHint: "Leader → \(activatorKey.uppercased())",
                configuration: .list
            )

            guard await addCollection(collection, mutationPermit: permit) else { return nil }
            AppLogger.shared.log("📚 [RuleCollections] Created new layer: \(sanitizedName) (Leader → \(activatorKey.uppercased()))")
            return sanitizedName
        }
    }

    /// Update a single-key picker collection's selected output and regenerate its mapping
    func updateCollectionOutput(id: UUID, output: String) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            guard var candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
            else { return }
            let leaderSnapshot = snapshotLeaderPreference()
            let turnsOn = !candidate.isEnabled
            let keysBefore = Set(candidate.mappings.map(\.input))
            candidate.choose(output)
            candidate.isEnabled = true
            if turnsOn || Set(candidate.mappings.map(\.input)) != keysBefore {
                // Offers the Leader key when the rule needs it, and asks about clashes,
                // which a choice that moves the rule to other keys can also cause.
                _ = await toggleCollectionResult(
                    id: id, isEnabled: true, bypassOwnershipCheck: true, configurationOverride: candidate.configuration,
                    mappingsOverride: candidate.mappings, mutationPermit: permit
                )
                return
            }
            if let index = ruleCollections.firstIndex(where: { $0.id == id }) { ruleCollections[index] = candidate }
            else { ruleCollections.append(candidate) }
            if id == RuleCollectionIdentifier.leaderKey {
                syncLeaderKeyPreference(key: output, enabled: true)
            }
            dedupeRuleCollectionsInPlace()
            refreshLayerIndicatorState()
            await commitRuleMutation(snapshot: snapshot, failureContext: candidate.name,
                                     leaderPreferenceBefore: id == RuleCollectionIdentifier.leaderKey ? leaderSnapshot : nil,
                                     mutationPermit: permit)
        }
    }

    /// Update a tap-hold picker collection's tap output
    func updateCollectionTapOutput(id: UUID, tapOutput: String) async {
        if id == RuleCollectionIdentifier.capsLockRemap, tapOutput == CapsWordOptions.tapOutput {
            // The picker and Caps Word sheet must remember the same prior tap.
            _ = await editCapsWord(.capsLockTap(true))
            return
        }
        _ = await updateCollectionSettings(id: id) { rule in
            rule.configuration.updateSelectedTapOutput(tapOutput)
        }
    }

    /// Update a tap-hold picker collection's hold output
    func updateCollectionHoldOutput(id: UUID, holdOutput: String) async {
        _ = await updateCollectionSettings(id: id) { rule in
            rule.configuration.updateSelectedHoldOutput(holdOutput)
        }
    }

    /// Update a layer preset picker collection's selected preset
    func updateCollectionLayerPreset(id: UUID, presetId: String) async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return }
            let rule = ruleCollections.first { $0.id == id } ?? RuleCollectionCatalog().defaultCollections().first { $0.id == id }
            if var configuration = rule?.configuration, rule?.isEnabled == false {
                configuration.updateSelectedPreset(presetId)
                _ = await toggleCollectionResult(
                    id: id, isEnabled: true, bypassOwnershipCheck: true, configurationOverride: configuration, mutationPermit: permit
                )
                return
            }
            _ = await updateCollectionSettings(id: id, mutationPermit: permit) { rule in
                rule.configuration.updateSelectedPreset(presetId)
            }
        }
    }

    /// Update window snapping key convention (Standard vs Vim)
    func updateWindowKeyConvention(id: UUID, convention: WindowKeyConvention) async {
        _ = await updateCollectionSettings(id: id, enableExisting: false) { rule in
            rule.windowKeyConvention = convention
            rule.mappings = RuleCollectionCatalog.windowMappings(for: convention)
        }
    }

    /// Update function key mode (Media Keys vs Function Keys)
    func updateFunctionKeyMode(id: UUID, mode: FunctionKeyMode) async {
        _ = await updateCollectionSettings(id: id) { rule in
            rule.functionKeyMode = mode
            rule.mappings = RuleCollectionCatalog.functionKeyMappings(for: mode)
        }
    }

    /// Update home row mods configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateHomeRowModsConfig(id: UUID, config: HomeRowModsConfig, expected: HomeRowModsConfig? = nil) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return false }
            // Practice and Undo may have waited behind another settings edit.
            if let expected {
                guard let live = ruleCollections.first(where: { $0.id == id }), live.isEnabled,
                      live.configuration.homeRowModsConfig == expected else { return false }
            }
            guard var candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
            else {
                return false
            }

            let wasNewlyEnabled = !candidate.isEnabled
            candidate.configuration.updateHomeRowModsConfig(config)
            candidate.isEnabled = true

            let appliedProviderIDs = await applyProposedCollectionWithPrerequisites(
                candidate,
                mutationPermit: permit
            )
            return appliedProviderIDs != nil && wasNewlyEnabled
        }
    }

    /// Update home row layer toggles configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateHomeRowLayerTogglesConfig(id: UUID, config: HomeRowLayerTogglesConfig) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return false }
            guard var candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
            else {
                return false
            }

            let wasNewlyEnabled = !candidate.isEnabled
            candidate.configuration.updateHomeRowLayerTogglesConfig(config)
            candidate.isEnabled = true

            let appliedProviderIDs = await applyProposedCollectionWithPrerequisites(
                candidate,
                mutationPermit: permit
            )
            return appliedProviderIDs != nil && wasNewlyEnabled
        }
    }

    /// Update chord groups configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateChordGroupsConfig(id: UUID, config: ChordGroupsConfig) async -> Bool {
        await updateCollectionSettings(id: id) { rule in
            rule.configuration.updateChordGroupsConfig(config)
        }
    }

    /// Return whether the edit was committed, including edits to active paths.
    /// A cancelled prerequisite or failed write must keep the draft editable.
    @discardableResult
    func updateSequencesConfig(id: UUID, config: SequencesConfig) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil,
                  var candidate = ruleCollections.first(where: { $0.id == id })
                  ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id }) else { return false }
            candidate.configuration.updateSequencesConfig(config)
            candidate.isEnabled = true
            let applied = await applyProposedCollectionWithPrerequisites(candidate, mutationPermit: permit)
            return applied != nil
        }
    }

    /// Update launcher grid configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateLauncherConfig(id: UUID, config: LauncherGridConfig) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return false }
            guard let candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
            else {
                return false
            }

            let wasNewlyEnabled = !candidate.isEnabled
            let applied = await applyLauncherConfig(id: id, config: config, mutationPermit: permit)
            return applied && wasNewlyEnabled
        }
    }

    /// Merge a drawer edit under the same lease that commits JSON and generated
    /// configuration. Hidden mappings and edits from other surfaces stay intact.
    @discardableResult
    func editLauncherConfiguration(
        _ edit: @escaping @MainActor @Sendable (inout LauncherGridConfig) -> Void
    ) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return false }
            let id = RuleCollectionIdentifier.launcher
            guard var candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id }),
                var config = candidate.configuration.launcherGridConfig
            else { return false }
            let previous = config
            edit(&config)
            guard config != previous else { return true }
            candidate.configuration.updateLauncherGridConfig(config)
            let applied = await applyProposedCollectionWithPrerequisites(candidate, mutationPermit: permit)
            guard applied != nil else { return false }
            await warmLauncherIconCache(for: config)
            return true
        }
    }

    /// Applies and persists launcher configuration, optionally leaving the
    /// runtime reload to a typed caller.
    /// - Returns: `true` only when the proposed configuration was saved.
    @discardableResult
    func applyLauncherConfig(
        id: UUID,
        config: LauncherGridConfig,
        skipReload: Bool = false,
        mutationPermit: ConfigurationOperationGate.Permit? = nil
    ) async -> Bool {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return false }
            guard var candidate = ruleCollections.first(where: { $0.id == id })
                ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id })
            else {
                return false
            }
            guard case .launcherGrid = candidate.configuration else {
                return false
            }

            candidate.configuration.updateLauncherGridConfig(config)
            candidate.isEnabled = true

            let appliedProviderIDs = await applyProposedCollectionWithPrerequisites(
                candidate,
                skipReload: skipReload,
                mutationPermit: permit
            )
            guard appliedProviderIDs != nil else {
                return false
            }

            await warmLauncherIconCache(for: config)
            return true
        }
    }

    /// Update auto shift symbols configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateAutoShiftSymbolsConfig(id: UUID, config: AutoShiftSymbolsConfig) async -> Bool {
        await updateCollectionSettings(id: id, enableExisting: false) { rule in
            rule.configuration.updateAutoShiftSymbolsConfig(config)
        }
    }

    /// Update key repeat control configuration
    /// - Returns: `true` if the collection was newly enabled (was disabled before this call)
    @discardableResult
    func updateKeyRepeatControlConfig(id: UUID, config: KeyRepeatControlConfig) async -> Bool {
        await updateCollectionSettings(id: id, enableExisting: false) { rule in
            rule.configuration.updateKeyRepeatControlConfig(config)
        }
    }

    /// Update window snapping activation mode
    /// - Returns: name of auto-enabled dependency, or nil
    func updateWindowSnappingActivationMode(id: UUID, mode: WindowSnappingActivationMode) async -> String? {
        await withRuleMutation(failure: nil) { [self] permit in
            guard await recoverAndSnapshotRuleState(mutationPermit: permit) != nil else { return nil }
            guard var candidate = ruleCollections.first(where: { $0.id == id }) else {
                return nil
            }

            candidate.activateWindows(with: mode)

            guard let enabledProviderIDs = await applyProposedCollectionWithPrerequisites(
                candidate,
                nonInteractiveChoice: .enableRequiredProvidersAndApply,
                mutationPermit: permit
            ) else {
                return nil
            }

            return enabledProviderIDs.compactMap { providerID in
                ruleCollections.first(where: { $0.id == providerID })?.name
            }.first
        }
    }

    /// Pre-cache icons for launcher mappings (called when config changes)
    func warmLauncherIconCache(for config: LauncherGridConfig) async {
        let enabledMappings = config.mappings.filter(\.isEnabled)
        AppLogger.shared.debug("🖼️ [RuleCollections] Warming cache for \(enabledMappings.count) launcher mappings")

        for mapping in enabledMappings {
            await IconResolverService.shared.preloadIcon(for: mapping.action)
        }
    }

    /// Pre-cache icons for layer-based app launches (e.g., Vim nav mode apps)
    func warmLayerIconCache(for collection: RuleCollection) async {
        await IconResolverService.shared.preloadLayerIcons(from: [collection])
    }

    /// Update the Leader without rewriting chained layers or independent shortcuts.
    func updateLeaderKey(_ newKey: String, mutationPermit: ConfigurationOperationGate.Permit? = nil) async {
        await withRuleMutation(using: mutationPermit, failure: ()) { [self] permit in
            AppLogger.shared.log("🔑 [RuleCollections] Updating leader key to '\(newKey)'")
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            let leaderPreferenceSnapshot = snapshotLeaderPreference()

            syncLeaderKeyPreference(key: newKey, enabled: true)
            dedupeRuleCollectionsInPlace()
            refreshLayerIndicatorState()
            await commitRuleMutation(snapshot: snapshot, failureContext: String(localized: "Leader Key"),
                                     leaderPreferenceBefore: leaderPreferenceSnapshot, mutationPermit: permit)
        }
    }

    /// Include the actual Leader binding in the same save as its rule,
    /// including when the user enables it from the prerequisites dialog.
    func stageLeaderSelection() {
        guard let leader = ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.leaderKey }) else { return }
        syncLeaderKeyPreference(key: leader.isEnabled ? leaderKeyOutput(from: leader) : nil, enabled: leader.isEnabled)
    }

    private func leaderKeyOutput(from collection: RuleCollection) -> String? {
        guard let config = collection.configuration.singleKeyPickerConfig else { return nil }
        return config.selectedOutput ?? config.presetOptions.first?.output
    }

    private func syncLeaderKeyPreference(key: String? = nil, enabled: Bool, persistImmediately: Bool = false) {
        var preference = preferencesService.leaderKeyPreference
        if let key {
            preference.key = key
        }
        preference.enabled = enabled
        // Only the base → Navigation activators follow Leader. A branch
        // such as Navigation → W and the launcher keep their own keys.
        ruleCollections = LeaderKeyPreference.reconcileLeaderActivators(
            in: ruleCollections,
            key: enabled ? preference.key : LeaderKeyPreference.default.key,
            targetLayer: preference.targetLayer
        )
        if persistImmediately { preferencesService.leaderKeyPreference = preference }
        else { pendingLeaderKeyPreference = preference }
    }

    /// Reconcile the system `leaderKeyPreference` (and the base→nav leader activator) from
    /// the enabled Leader Key collection's `selectedOutput`.
    ///
    /// The in-app picker routes through `updateLeaderKey`, which keeps both stores in
    /// sync. Headless mutations — direct JSON edits and import/restore — change
    /// `selectedOutput` without touching `leaderKeyPreference`, so config generation
    /// (which derives the leader key from the preference) would silently ignore them.
    /// Calling this on the in-process load paths (`bootstrap`/`replaceCollections`)
    /// reconciles the preference so a subsequent app/daemon config regen honors the
    /// edited collection. See issue #889.
    ///
    /// The standalone `keypath-cli config apply` path runs the equivalent reconcile in
    /// `ConfigFacade.applyConfiguration` (it never constructs a `RuleCollectionsManager`),
    /// sharing the pure rule in `LeaderKeyPreference.reconciled(from:current:)` /
    /// `.reconcileLeaderActivators(in:key:targetLayer:)`. Unifying config *generation* on the
    /// collection as the single source of truth is still deferred to #865/#888.
    ///
    /// Only an *explicit* `selectedOutput` reconciles — a nil `selectedOutput` means the
    /// collection expresses no opinion, so a leader key configured via the system
    /// preference path is left untouched (no fallback to the first preset).
    ///
    /// Scope (see #889): this only reconciles the enabled-with-explicit-output case. A
    /// headless edit that *disables* a previously-reconciled collection leaves
    /// `leaderKeyPreference` stale (still enabled with the old key). Forcing it disabled
    /// here would clobber a leader configured via the system-preference path while the
    /// collection is off, so full bidirectional reconciliation is deferred to the
    /// single-source-of-truth work in #865/#888.
    /// - Returns: `true` if it staged a preference/activator change for the caller's rule
    ///   transaction, `false` if it was a no-op.
    @discardableResult
    func reconcileLeaderKeyFromCollection(persistImmediately: Bool = false) -> Bool {
        let current = pendingLeaderKeyPreference ?? preferencesService.leaderKeyPreference
        // Shared, pure reconcile rule — same statement the CLI apply path uses
        // (ConfigFacade), so all headless paths agree. See LeaderKeyPreference.reconciled.
        guard let reconciled = LeaderKeyPreference.reconciled(from: ruleCollections, current: current) else {
            return false
        }

        AppLogger.shared.log(
            "🔑 [RuleCollections] Reconciling leader key from collection selectedOutput: '\(reconciled.key)' (was '\(current.key)', enabled=\(current.enabled))"
        )
        syncLeaderKeyPreference(key: reconciled.key, enabled: true, persistImmediately: persistImmediately)
        return true
    }

    /// The store serializes creation dates to whole seconds. Subsecond
    /// precision is not an edit. All assignment fields must still match.
    func matchesPersistedRule(_ expected: CustomRule) -> Bool {
        guard var current = customRules.first(where: { $0.id == expected.id }) else { return false }
        current.createdAt = expected.createdAt
        return current == expected
    }

    /// Save or update a custom rule
    /// - Parameters:
    ///   - autoResolveConflicts: When true, automatically wins over conflicting rules without prompting.
    @discardableResult
    func saveCustomRule(_ rule: CustomRule, expected: CustomRule? = nil, requireVacant: Bool = false, skipReload: Bool = false, autoResolveConflicts: Bool = false,
                        mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> Bool
    {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] permit in
            AppLogger.shared.log("💾 [CustomRules] saveCustomRule called: id=\(rule.id), input='\(rule.input)', action='\(rule.action.displayName)'")
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            if let expected {
                guard expected.id == rule.id, matchesPersistedRule(expected) else { return false }
            } else if requireVacant, !inputIsVacant(for: rule) { return false }

            guard await updateCustomRuleInMemory(rule, autoResolveConflicts: autoResolveConflicts, mutationPermit: permit) else { return false }

            return await commitRuleMutation(snapshot: snapshot, skipReload: skipReload, mutationPermit: permit)
        }
    }

    struct RemapUndo: Sendable {
        let before: RuleStateSnapshot
        let after: RuleStateSnapshot
        let packsTurnedOff: [InstalledPackRecord]
    }

    struct RemapSaveOutcome: Sendable {
        let saved: Bool
        let undo: RemapUndo?
        static let failed = Self(saved: false, undo: nil)
    }

    /// A direct remap can replace the active rule seen by its caller.
    func saveRemap(_ rule: CustomRule) async -> RemapSaveOutcome {
        let target = customRules.first { $0.id == rule.id } ?? customRules.first {
            $0.isEnabled && $0.targetLayer == rule.targetLayer && $0.isForKey(rule.input)
        }
        return await saveRemap(rule, expected: target)
    }

    private func inputIsVacant(for rule: CustomRule) -> Bool {
        !customRules.contains { $0.id == rule.id || ($0.isEnabled && $0.targetLayer == rule.targetLayer && $0.isForKey(rule.input)) }
    }

    /// A nil expectation means the editor saw an unassigned input.
    func saveRemap(_ rule: CustomRule, expected: CustomRule?) async -> RemapSaveOutcome {
        await withRuleMutation(failure: RemapSaveOutcome.failed) { [self] permit in
            guard let before = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return .failed }
            if let expected {
                guard matchesPersistedRule(expected), expected.isForKey(rule.input), expected.targetLayer == rule.targetLayer,
                      expected.id == rule.id || (expected.isEnabled && !customRules.contains { $0.id == rule.id }) else { return .failed }
            } else if !inputIsVacant(for: rule) {
                return .failed
            }
            if rule.isRedundantOnBase, customRules.contains(where: { $0.id == rule.id }) {
                // Set back to itself: a leftover rule could clash with a pack later.
                customRules.removeAll { $0.id == rule.id }
                refreshLayerIndicatorState()
            } else if await !updateCustomRuleInMemory(rule, autoResolveConflicts: true, mutationPermit: permit) {
                return .failed
            }
            let result = await commitRuleMutationResult(snapshot: before, mutationPermit: permit)
            return await remapSaveOutcome(before: before, result: result)
        }
    }

    func remapSaveOutcome(before: RuleStateSnapshot, result: SaveResult) async -> RemapSaveOutcome {
        guard result.success, result.reloadResult?.isSuccess == true
        else { return RemapSaveOutcome(saved: result.success, undo: nil) }
        // The save owner can resolve another conflict while staging the configuration.
        var after = snapshotRuleState()
        guard let persistedRules = try? await customRulesStore.rulesInPersistenceFormat(after.customRules)
        else { return RemapSaveOutcome(saved: true, undo: nil) }
        after.customRules = persistedRules
        let undo = before != after ? RemapUndo(before: before, after: after, packsTurnedOff: result.packsTurnedOff) : nil
        return RemapSaveOutcome(saved: true, undo: undo)
    }

    func undoRemap(_ undo: RemapUndo) async -> Bool {
        await withRuleMutation(failure: false) { [self] permit in
            guard let current = await recoverAndSnapshotRuleState(mutationPermit: permit),
                  let rules = Self.revertingRemapChanges(current.customRules, before: undo.before.customRules, after: undo.after.customRules),
                  let collections = Self.revertingRemapChanges(current.collections, before: undo.before.collections, after: undo.after.collections)
            else { return false }
            customRules = rules
            ruleCollections = collections

            let restoredRules = rules.filter { $0.isEnabled && !current.customRules.contains($0) }
            let restoredCollections = collections.filter { $0.isEnabled && !current.collections.contains($0) }
            guard !restoredRules.contains(where: { conflictInfo(for: $0) != nil }),
                  !restoredCollections.contains(where: { conflictInfo(for: $0) != nil })
            else {
                customRules = current.customRules
                ruleCollections = current.collections
                return false
            }
            refreshLayerIndicatorState()
            // A leftover record of a pack that was already off stays gone.
            let on = Set(collections.filter(\.isEnabled).map(\.id))
            let packs = undo.packsTurnedOff.filter { record in
                PackRegistry.pack(id: record.packID)?.associatedCollectionID.map(on.contains) == true
            }
            return await commitRuleMutationResult(
                snapshot: current, packRecord: .init(tracker: installedPackTracker, restoring: packs),
                resolvesMappingConflicts: false, mutationPermit: permit
            ).success
        }
    }

    static func revertingRemapChanges<Item: Identifiable & Equatable>(
        _ current: [Item], before: [Item], after: [Item]
    ) -> [Item]? {
        var restored = current
        for id in Set(before.map(\.id) + after.map(\.id)) {
            let previous = before.first { $0.id == id }
            let saved = after.first { $0.id == id }
            guard previous != saved else { continue }
            let index = restored.firstIndex { $0.id == id }
            guard index.map({ restored[$0] }) == saved else { return nil }
            if let index {
                if let previous { restored[index] = previous }
                else { restored.remove(at: index) }
            } else if let previous {
                let nextID = before.drop(while: { $0.id != id }).dropFirst().first { item in
                    restored.contains { $0.id == item.id }
                }?.id
                let insertion = restored.firstIndex { $0.id == nextID } ?? restored.endIndex
                restored.insert(previous, at: insertion)
            }
        }
        return restored
    }

    /// Prepare the intended rule state under admission. Persistence belongs to the
    /// caller so the mapper can retain its transaction through runtime recovery.
    func updateCustomRuleInMemory(_ rule: CustomRule, autoResolveConflicts: Bool = false,
                                  mutationPermit: ConfigurationOperationGate.Permit) async -> Bool
    {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] _ in
            if rule.isEnabled,
               let conflict = conflictInfo(for: rule)
            {
                if autoResolveConflicts {
                    AppLogger.shared.log(
                        "🔄 [CustomRules] Auto-resolving conflict: \(rule.displayTitle) wins over \(conflict.displayName) on \(conflict.keys)"
                    )
                    await disableConflicting(conflict.source, regenerate: false)
                } else {
                    let context = RuleConflictContext(
                        newRule: .customRule(rule),
                        existingRule: conflict.source,
                        conflictingKeys: conflict.keys
                    )

                    AppLogger.shared.log(
                        "⚠️ [CustomRules] Conflict saving \(rule.displayTitle) vs \(conflict.displayName) on \(conflict.keys)"
                    )

                    guard let choice = await onConflictResolution?(context) else {
                        return false
                    }

                    switch choice {
                    case .keepNew:
                        await disableConflicting(conflict.source, regenerate: false)
                    case .keepExisting:
                        return false
                    }
                }
            }

            let existingIndex = customRules.firstIndex(where: { $0.id == rule.id })

            if let index = existingIndex {
                AppLogger.shared.log("💾 [CustomRules] Updating existing rule at index \(index)")
                customRules[index] = rule
            } else {
                AppLogger.shared.log("💾 [CustomRules] Adding new rule (count will be \(customRules.count + 1))")
                customRules.append(rule)
            }

            return true
        }
    }

    /// Toggle a custom rule. A missing rule or a declined dialog has no save result.
    @discardableResult
    func toggleCustomRule(id: UUID, isEnabled: Bool, expected: CustomRule? = nil) async -> SaveResult? {
        do {
            return try await withStagedRuleMutation { @MainActor [self] permit in
                try await recoverRuleState(mutationPermit: permit)
                let snapshot = snapshotRuleState()
                if let expected, expected.id != id || !matchesPersistedRule(expected) {
                    return .failure(NSError(domain: "KeyPath.Mapper", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "This rule changed. Select the key again before editing.")
                    ]))
                }
                guard let existing = customRules.first(where: { $0.id == id }) else { return nil }

                if !isEnabled {
                    guard await confirmedDisableOfProvider(id: existing.id, name: existing.displayTitle) else {
                        return nil
                    }
                }

                if isEnabled, let conflict = conflictInfo(for: existing) {
                    let context = RuleConflictContext(
                        newRule: .customRule(existing),
                        existingRule: conflict.source,
                        conflictingKeys: conflict.keys
                    )
                    guard await onConflictResolution?(context) == .keepNew else { return nil }
                    await disableConflicting(conflict.source, regenerate: false)
                }

                if let index = customRules.firstIndex(where: { $0.id == id }) {
                    customRules[index].isEnabled = isEnabled
                }
                return await commitRuleMutationResult(snapshot: snapshot, mutationPermit: permit)
            }
        } catch is CancellationError {
            return nil
        } catch {
            onError?(error.localizedDescription)
            return .failure(error)
        }
    }

    /// Remove a custom rule
    func removeCustomRule(id: UUID, expected: CustomRule? = nil, mutationPermit: ConfigurationOperationGate.Permit? = nil) async {
        await withRuleMutation(using: mutationPermit, failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            if let expected {
                guard expected.id == id, matchesPersistedRule(expected) else { return }
            }
            let beforeCount = customRules.count
            AppLogger.shared.log("🗑️ [CustomRules] removeCustomRule called: id=\(id), beforeCount=\(beforeCount)")
            customRules.removeAll { $0.id == id }
            let afterCount = customRules.count
            AppLogger.shared.log("🗑️ [CustomRules] After removal: afterCount=\(afterCount), removed=\(beforeCount - afterCount)")
            _ = await commitRuleMutation(snapshot: snapshot, mutationPermit: permit)
        }
    }

    /// Clear all custom rules (without affecting rule collections)
    func clearAllCustomRules() async {
        await withRuleMutation(failure: ()) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return }
            let count = customRules.count
            AppLogger.shared.log("🧹 [CustomRules] Clearing all \(count) custom rules")
            customRules.removeAll()
            if await commitRuleMutation(snapshot: snapshot, mutationPermit: permit) {
                AppLogger.shared.log("✅ [CustomRules] All custom rules cleared")
            }
        }
    }

    /// Create or update a custom rule for the given input/output
    func makeCustomRule(input: String, output: String, layer: RuleCollectionLayer? = nil) -> CustomRule {
        let action: KeyAction = output.hasPrefix("(") ? .rawKanata(output) : .keystroke(key: output)
        if let existing = getCustomRule(forInput: input, layer: layer), existing.isEnabled {
            return CustomRule(
                id: existing.id,
                title: existing.title,
                input: input,
                action: action,
                shiftedOutput: existing.shiftedOutput,
                isEnabled: true,
                notes: existing.notes,
                createdAt: existing.createdAt,
                targetLayer: layer ?? existing.targetLayer,
                deviceOverrides: existing.deviceOverrides
            )
        } else {
            return CustomRule(input: input, action: action, targetLayer: layer ?? .base)
        }
    }

    /// Get existing custom rule for the given input key, if any
    func getCustomRule(forInput input: String, layer: RuleCollectionLayer? = nil) -> CustomRule? {
        let matches = customRules.filter { (layer == nil || $0.targetLayer == layer) && $0.isForKey(input) }
        let enabled = matches.filter(\.isEnabled)
        let candidates = enabled.isEmpty ? matches : enabled
        return candidates.first { $0.input.caseInsensitiveCompare(input) == .orderedSame } ?? candidates.first
    }
}

extension RuleCollectionsManager {
    /// Revalidate the complete proposal under the operation lease, then commit it once.
    func applyRuleSetup(candidate: RuleCollection, providerIDs: [UUID],
                        disablingIDs: Set<UUID> = [], skipReload: Bool = false,
                        reloadHandler: (@MainActor @Sendable () async -> ReloadResult)? = nil,
                        packRecord: InstalledPackTracker.RecordChange? = nil,
                        mutationPermit: ConfigurationOperationGate.Permit) async -> SaveResult
    {
        let snapshot = snapshotRuleState()
        let leaderSnapshot = snapshotLeaderPreference()
        func reject(_ message: String) -> SaveResult {
            ruleCollections = snapshot.collections
            customRules = snapshot.customRules
            pendingLeaderKeyPreference = nil
            refreshLayerIndicatorState()
            return .failure(KeyPathError.configuration(.validationFailed(errors: [message])))
        }
        let missing = prerequisites(for: candidate, disablingCollectionIDs: disablingIDs)
        let permitted = Set(missing.flatMap(\.availableProviderCollectionIDs))
        guard Set(providerIDs).isSubset(of: permitted),
              missing.allSatisfy({ !Set($0.availableProviderCollectionIDs).isDisjoint(with: providerIDs) })
        else {
            return reject(String(localized: "Choose a supporting rule for each requirement."))
        }
        for index in ruleCollections.indices where disablingIDs.contains(ruleCollections[index].id) {
            ruleCollections[index].isEnabled = false
        }
        applyPrerequisiteChangeInMemory(candidate: candidate, providerIDs: providerIDs)
        let selected = Set(providerIDs + [candidate.id])
        let graph = RuleCollectionDependencyGraphAdapter().build(collections: ruleCollections, customRules: customRules)
        for id in selected {
            for requirement in graph.requirements(for: id) where graph.activeProviders(for: requirement.capability).isEmpty {
                return reject(String(localized: "This option needs another supporting rule. Choose a different activation method."))
            }
            guard let collection = ruleCollections.first(where: { $0.id == id }) else { continue }
            if let conflict = conflictInfo(for: collection) {
                return reject(
                    String(
                        localized: "\(collection.name) conflicts with \(conflict.displayName) on \(conflict.keys.sorted().joined(separator: ", ")). Choose another activation method to keep your existing shortcuts."
                    )
                )
            }
        }
        if selected.contains(RuleCollectionIdentifier.leaderKey) {
            stageLeaderSelection()
        }
        return await commitRuleMutationResult(snapshot: snapshot, skipReload: skipReload,
                                              failureContext: candidate.name,
                                              leaderPreferenceBefore: selected.contains(RuleCollectionIdentifier.leaderKey) ? leaderSnapshot : nil,
                                              packRecord: packRecord, reloadHandler: reloadHandler, mutationPermit: mutationPermit)
    }
}
