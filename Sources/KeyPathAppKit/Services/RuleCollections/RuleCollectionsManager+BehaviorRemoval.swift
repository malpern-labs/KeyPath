import Foundation
import KeyPathRulesCore

extension RuleCollectionsManager {
    struct BehaviorRemovalOutcome: Sendable {
        enum Result: Equatable, Sendable {
            case removed
            case notPresent
            case blockedByLaterTap
            case managedElsewhere
            case failed
        }

        let result: Result
        var undo: RemapUndo?
    }

    /// Remove one added behavior from a saved rule as a single write. The rule is
    /// read under the same admission as the write, so a newer edit is never lost.
    func removeBehavior(_ behavior: AddedBehavior, input: String, layer: RuleCollectionLayer, ruleID: UUID? = nil, allowDisabled: Bool = false,
                        expected: CustomRule? = nil) async -> BehaviorRemovalOutcome
    {
        await withRuleMutation(failure: BehaviorRemovalOutcome(result: .failed)) { [self] permit in
            guard let before = await recoverAndSnapshotRuleState(mutationPermit: permit) else {
                return BehaviorRemovalOutcome(result: .failed)
            }
            let match = if let ruleID {
                customRules.first { $0.id == ruleID && $0.targetLayer == layer && $0.isForKey(input) }
            } else {
                getCustomRule(forInput: input, layer: layer)
            }
            if let expected, match?.id != expected.id || !matchesPersistedRule(expected) { return BehaviorRemovalOutcome(result: .failed) }
            if let match, !match.isEnabled, !(allowDisabled && match.id == ruleID) {
                return BehaviorRemovalOutcome(result: .failed)
            }
            guard let rule = match,
                  let index = customRules.firstIndex(where: { $0.id == rule.id })
            else { return BehaviorRemovalOutcome(result: .notPresent) }

            switch rule.removing(behavior) {
            case let .update(updated): customRules[index] = updated
            case .delete: customRules.remove(at: index)
            case .notPresent: return BehaviorRemovalOutcome(result: .notPresent)
            case .blockedByLaterTap: return BehaviorRemovalOutcome(result: .blockedByLaterTap)
            case .managedElsewhere: return BehaviorRemovalOutcome(result: .managedElsewhere)
            }
            refreshLayerIndicatorState()
            let saved = await commitRuleMutationResult(
                snapshot: before, resolvesMappingConflicts: false, mutationPermit: permit
            )
            let outcome = await remapSaveOutcome(before: before, result: saved)
            return BehaviorRemovalOutcome(result: outcome.saved ? .removed : .failed, undo: outcome.undo)
        }
    }
}
