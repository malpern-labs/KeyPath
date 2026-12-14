import KeyPathRulesCore

extension RuleCollectionsManager {
    enum HomeRowKeyResult: Equatable, Sendable {
        case saved
        case conflict(String)
        case unavailable
    }

    /// A disabled pack can be configured before install. Activation and its
    /// conflict review still belong to the normal pack installation flow.
    func changeHomeRowKeys(from original: HomeRowModsConfig, to next: HomeRowModsConfig, enabled: Bool) async -> HomeRowKeyResult {
        await withRuleMutation(failure: HomeRowKeyResult.unavailable) { [self] permit in
            let id = RuleCollectionIdentifier.homeRowMods
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit),
                  HomeRowSetup.supports(original), HomeRowSetup.supports(next),
                  var candidate = ruleCollections.first(where: { $0.id == id })
                  ?? RuleCollectionCatalog().defaultCollections().first(where: { $0.id == id }),
                  candidate.isEnabled == enabled,
                  candidate.configuration.homeRowModsConfig == original
            else { return .unavailable }

            do {
                if let owner = try await installedPackTracker.ownerForMutation(id), owner != PackRegistry.homeRowMods.id {
                    return .unavailable
                }
            } catch { return .unavailable }

            candidate.configuration = .homeRowMods(next)
            if enabled, let conflict = conflictInfo(for: candidate) {
                return .conflict(conflict.displayName)
            }
            if let index = ruleCollections.firstIndex(where: { $0.id == id }) {
                ruleCollections[index] = candidate
            } else {
                ruleCollections.append(candidate)
            }
            let result = await commitRuleMutationResult(
                snapshot: snapshot, skipReload: !enabled, failureContext: candidate.name,
                resolvesMappingConflicts: false, mutationPermit: permit
            )
            return result.success ? .saved : .unavailable
        }
    }
}
