import Foundation
import KeyPathCore
import KeyPathRulesCore

extension RuleCollectionsManager {
    enum TurnOffKeyOutcome: Sendable {
        /// Nil undo: it is off, but one click cannot bring it back.
        case turnedOff(RemapUndo?)
        /// Something else changed what the key does since the person looked.
        case changed
        /// The person kept it on when told what needs it.
        case cancelled
        case failed
    }

    /// Turn off what a key does. What to change is worked out again under the same
    /// admission as the write, and nothing happens unless it is still what was shown.
    func turnOffKey(_ input: String, layer: RuleCollectionLayer, expecting shown: KeyAnswer) async -> TurnOffKeyOutcome {
        await withRuleMutation(failure: .failed) { [self] permit in
            guard let before = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return .failed }
            let saved = SavedRules(collections: ruleCollections, customRules: customRules)
            guard saved.answer(for: input, layer: layer) == shown else { return .changed }

            let result: SaveResult
            switch shown.reach {
            case let .rule(id):
                guard let index = customRules.firstIndex(where: { $0.id == id }) else { return .changed }
                guard await confirmedDisableOfProvider(id: id, name: customRules[index].displayTitle) else { return .cancelled }
                customRules[index].isEnabled = false
                refreshLayerIndicatorState()
                result = await commitRuleMutationResult(snapshot: before, resolvesMappingConflicts: false, mutationPermit: permit)
            case let .key(id, configuration):
                guard let index = ruleCollections.firstIndex(where: { $0.id == id }) else { return .changed }
                ruleCollections[index].configuration = configuration
                refreshLayerIndicatorState()
                result = await commitRuleMutationResult(snapshot: before, resolvesMappingConflicts: false, mutationPermit: permit)
            case let .collection(id):
                do {
                    guard let collection = ruleCollections.first(where: { $0.id == id }) else { return .changed }
                    guard await confirmedDisableOfProvider(id: id, name: collection.name) else { return .cancelled }
                    if let owner = try await installedPackTracker.ownerForMutation(id) {
                        return try await Self.$confirmedProvider.withValue(id) {
                            try await turnOffPack(owner, before: before, permit: permit)
                        }
                    }
                } catch {
                    AppLogger.shared.error("❌ [RuleCollections] Could not turn off a pack: \(error.localizedDescription)")
                    return .failed
                }
                result = await Self.$confirmedProvider.withValue(id) {
                    await toggleCollectionResult(id: id, isEnabled: false, mutationPermit: permit)
                }
            }
            let outcome = await remapSaveOutcome(before: before, result: result)
            guard outcome.saved else { return .failed }
            // Undo restores rules, not the Leader preference that goes with this one.
            return .turnedOff(shown.reach == .collection(RuleCollectionIdentifier.leaderKey) ? nil : outcome.undo)
        }
    }

    private func turnOffPack(
        _ packID: String, before: RuleStateSnapshot, permit: ConfigurationOperationGate.Permit
    ) async throws -> TurnOffKeyOutcome {
        let record = await installedPackTracker.record(for: packID)
        if let notice = try await PackInstaller.shared.uninstall(
            packID: packID, manager: self, installedPackTracker: installedPackTracker, mutationPermit: permit
        ) { onWarning?(notice) }
        var after = snapshotRuleState()
        after.customRules = try await customRulesStore.rulesInPersistenceFormat(after.customRules)
        // A pack that runs others put their earlier settings back, which Undo cannot redo.
        guard let record, let pack = PackRegistry.pack(id: packID), pack.managedDefaults.isEmpty,
              pack.associatedCollectionID != RuleCollectionIdentifier.leaderKey, before != after
        else { return .turnedOff(nil) }
        return .turnedOff(RemapUndo(before: before, after: after, packsTurnedOff: [record]))
    }
}
