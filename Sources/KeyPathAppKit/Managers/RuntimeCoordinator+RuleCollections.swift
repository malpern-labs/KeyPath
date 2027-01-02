import Foundation
import KeyPathCore
import KeyPathRulesCore

extension RuntimeCoordinator {
    // MARK: - Rule Collections

    func catalogUpdatePreviews() -> [CatalogUpdatePreview] {
        ruleCollectionsManager.catalogUpdatePreviews()
    }

    func applyCatalogUpdate(_ preview: CatalogUpdatePreview) async -> CatalogUpdateApplicationResult {
        let result = await ruleCollectionsManager.applyCatalogUpdates(ids: [preview.id], reviewed: preview)
        if result.saveResult.success { refreshRuleMappings() }
        return result
    }

    func replaceRuleCollections(_ collections: [RuleCollection]) async {
        await ruleCollectionsManager.replaceCollections(collections)
        refreshRuleMappings()
    }

    @MainActor
    func applyKeyMappings(_ mappings: [KeyMapping]) {
        keyMappings = mappings
    }

    func refreshRuleMappings() {
        let mappings = ruleCollectionsManager.committedRuleCollections.enabledMappings() + ruleCollectionsManager.committedCustomRules.enabledMappings()
        applyKeyMappings(mappings)
    }

    func batchEnableCollections(ids: [UUID]) async {
        await ruleCollectionsManager.batchEnableCollections(ids: ids)
        refreshRuleMappings()
    }

    @discardableResult
    func addRuleCollection(_ collection: RuleCollection) async -> Bool {
        let result = await ruleCollectionsManager.addCollection(collection)
        refreshRuleMappings()
        return result
    }

    func updateCollectionOutput(id: UUID, output: String) async {
        await ruleCollectionsManager.updateCollectionOutput(id: id, output: output)
        refreshRuleMappings()
    }

    func updateCollectionTapOutput(id: UUID, tapOutput: String) async {
        await ruleCollectionsManager.updateCollectionTapOutput(id: id, tapOutput: tapOutput)
        refreshRuleMappings()
    }

    func updateCollectionHoldOutput(id: UUID, holdOutput: String) async {
        await ruleCollectionsManager.updateCollectionHoldOutput(id: id, holdOutput: holdOutput)
        refreshRuleMappings()
    }

    func updateCollectionLayerPreset(_ id: UUID, presetId: String) async {
        await ruleCollectionsManager.updateCollectionLayerPreset(id: id, presetId: presetId)
        refreshRuleMappings()
    }

    func updateWindowKeyConvention(_ id: UUID, convention: WindowKeyConvention) async {
        await ruleCollectionsManager.updateWindowKeyConvention(id: id, convention: convention)
        refreshRuleMappings()
    }

    func updateFunctionKeyMode(_ id: UUID, mode: FunctionKeyMode) async {
        await ruleCollectionsManager.updateFunctionKeyMode(id: id, mode: mode)
        refreshRuleMappings()
    }

    @discardableResult
    func updateHomeRowModsConfig(collectionId: UUID, config: HomeRowModsConfig, expected: HomeRowModsConfig? = nil) async -> Bool {
        let result = await ruleCollectionsManager.updateHomeRowModsConfig(id: collectionId, config: config, expected: expected)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateHomeRowLayerTogglesConfig(collectionId: UUID, config: HomeRowLayerTogglesConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateHomeRowLayerTogglesConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateChordGroupsConfig(collectionId: UUID, config: ChordGroupsConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateChordGroupsConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateSequencesConfig(collectionId: UUID, config: SequencesConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateSequencesConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateLauncherConfig(collectionId: UUID, config: LauncherGridConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateLauncherConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateAutoShiftSymbolsConfig(collectionId: UUID, config: AutoShiftSymbolsConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateAutoShiftSymbolsConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    @discardableResult
    func updateKeyRepeatControlConfig(collectionId: UUID, config: KeyRepeatControlConfig) async -> Bool {
        let result = await ruleCollectionsManager.updateKeyRepeatControlConfig(id: collectionId, config: config)
        refreshRuleMappings()
        return result
    }

    func updateWindowSnappingActivationMode(collectionId: UUID, mode: WindowSnappingActivationMode) async -> String? {
        let result = await ruleCollectionsManager.updateWindowSnappingActivationMode(id: collectionId, mode: mode)
        refreshRuleMappings()
        return result
    }

    func updateLeaderKey(_ newKey: String) async {
        await ruleCollectionsManager.updateLeaderKey(newKey)
        refreshRuleMappings()
    }

    @discardableResult
    func applyShortcutListGenerationInput(_ input: ShortcutListGenerationInput) async -> Bool {
        await ruleCollectionsManager.applyShortcutListGenerationInput(input)
    }

    @discardableResult
    func applyDeviceSelections(_ selections: [DeviceSelection]) async -> Bool {
        await ruleCollectionsManager.applyDeviceSelections(selections) { [weak self] in
            guard let self else { return false }
            return await restartKanata(reason: "Device selection changed")
        }
    }

    /// What admission says about saving `rule`, before anything is written.
    func reviewAdmission(forProposed rule: CustomRule) -> AdmissionReview {
        ruleCollectionsManager.reviewAdmission(forProposed: rule)
    }

    /// What admission says about turning `collection` on.
    func reviewAdmission(forEnabling collection: RuleCollection) -> AdmissionReview {
        ruleCollectionsManager.reviewAdmission(forEnabling: collection)
    }

    @discardableResult
    func saveCustomRule(_ rule: CustomRule, skipReload: Bool = false, autoResolveConflicts: Bool = false) async -> Bool {
        let saved = await ruleCollectionsManager.saveCustomRule(rule, skipReload: skipReload, autoResolveConflicts: autoResolveConflicts)
        refreshRuleMappings()
        if saved { SoundManager.shared.playGlassSound() }
        return saved
    }

    func removeCustomRule(withID id: UUID) async -> Bool {
        let removed = await ruleCollectionsManager.removeCustomRule(id: id)
        refreshRuleMappings()
        return removed
    }

    /// Clear the person's own rules, for every app and for single apps: both, or neither.
    /// A failure has been shown by the time this returns false.
    func clearAllCustomRules(appRules store: AppKeymapStore = .shared) async -> Bool {
        let manager = ruleCollectionsManager
        let cleared = await manager.withRuleMutation(failure: false) { [self] permit in
            guard let snapshot = await manager.recoverAndSnapshotRuleState(mutationPermit: permit) else { return false }
            let appRules: [AppKeymap]
            do {
                appRules = try await store.loadForMutation(permit)
                if !appRules.isEmpty {
                    try await mutateAppKeymaps(store: store, mutationPermit: permit) { $0.removeAll() }
                }
            } catch {
                manager.reportFailure(error, context: nil)
                return false
            }
            manager.customRules.removeAll()
            if await manager.commitRuleMutation(snapshot: snapshot, mutationPermit: permit) { return true }
            guard !appRules.isEmpty else { return false }
            // A task of its own, so that cancelling the clear does not stop this.
            await Task {
                do {
                    try await mutateAppKeymaps(store: store, mutationPermit: permit) { $0 = appRules }
                } catch {
                    manager.onError?(String(localized: "The rules for single apps were cleared and could not be put back: \(error.localizedDescription)"))
                }
            }.value
            return false
        }
        refreshRuleMappings()
        return cleared
    }

    /// Creates or returns an existing custom rule for the given input key.
    /// If a rule already exists with the same input, returns a copy with the same ID but updated output.
    /// This prevents duplicate keys in the generated Kanata config.
    func makeCustomRule(input: String, output: String, layer: RuleCollectionLayer? = nil) -> CustomRule {
        ruleCollectionsManager.makeCustomRule(input: input, output: output, layer: layer)
    }

    /// Get existing custom rule for the given input key, if any
    func getCustomRule(forInput input: String, layer: RuleCollectionLayer? = nil) -> CustomRule? {
        ruleCollectionsManager.getCustomRule(forInput: input, layer: layer)
    }
}
