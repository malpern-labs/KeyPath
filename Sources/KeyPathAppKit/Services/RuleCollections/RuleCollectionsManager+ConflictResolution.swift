import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore

extension RuleCollectionsManager {
    // MARK: - Save-time mapping-conflict resolution (#460)

    /// On a save-time mapping-conflict failure, if the conflicting parties are all
    /// real collections, prompt the user to disable one and retry the save (#460).
    /// - Returns: the retry result, or nil when the failure wasn't a resolvable
    ///   mapping conflict or the user cancelled (caller falls back to its error path).
    func tryResolveMappingConflict(_ error: Error, skipReload: Bool, mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> RulePersistenceResult? {
        await withRuleMutation(using: mutationPermit, failure: nil) { [self] permit in
            let snapshot = ruleCollections
            guard await resolveMappingConflictInMemory(error, mutationPermit: permit) else { return nil }
            let saved = await persistRules(skipReload: skipReload, mutationPermit: permit)
            if !saved.didPersist {
                ruleCollections = snapshot
                refreshLayerIndicatorState()
            }
            return saved
        }
    }

    /// Resolve the same existing conflict choice without choosing a persistence
    /// owner. The caller retains the original snapshot until its save settles.
    func resolveMappingConflictInMemory(_ error: Error, mutationPermit: ConfigurationOperationGate.Permit) async -> Bool {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] _ in
            // Each answer turns off one more rule, so asking ends by itself. A limit would
            // throw every answer away, and leave many clashes impossible to settle.
            guard let keyPathError = error as? KeyPathError,
                  case let .configuration(configError) = keyPathError,
                  case .mappingConflicts = configError,
                  let callback = onMappingConflictResolution
            else { return false }

            // Ask the engine about the state that just failed, so the dialog is
            // built from verdicts attributed by id, not by matching display names.
            let state = admissionState(
                collections: ruleCollections.filter { !isNeovimAppScopedReference($0) },
                customRules: customRules
            )
            guard let context = Self.mappingConflictContext(for: state) else { return false }

            guard let chosenID = await callback(context) else { return false } // cancelled → explanation
            if let index = ruleCollections.firstIndex(where: { $0.id == chosenID && $0.isEnabled }) {
                AppLogger.shared.log("🔧 [RuleCollections] Resolving mapping conflict by disabling '\(ruleCollections[index].name)' (#460)")
                ruleCollections[index].isEnabled = false
            } else if let index = customRules.firstIndex(where: { $0.id == chosenID && $0.isEnabled }) {
                AppLogger.shared.log("🔧 [RuleCollections] Resolving mapping conflict by disabling rule '\(customRules[index].displayTitle)'")
                customRules[index].isEnabled = false
            } else {
                return false
            }
            refreshLayerIndicatorState()
            return true
        }
    }

    /// The save-time dialog's content for `state`, from the engine's conflict
    /// verdicts: one explanation per conflict, and one option per rule or custom
    /// rule that could be turned off. Nil when there is no conflict or nothing
    /// to turn off (leader key vs chord group), which falls back to the plain
    /// explanation the caller already shows.
    static func mappingConflictContext(for state: AdmissionEngine.State) -> MappingConflictContext? {
        let verdicts = AdmissionEngine.evaluate(state).filter { if case .conflict = $0.reason { return true }; return false }
        guard !verdicts.isEmpty else { return nil }
        let name = nameLookup(state)
        let presentations = verdicts.map { AdmissionVerdictPresenter.present($0, name: name) }
        var seen = Set<UUID>()
        let options: [MappingConflictOption] = presentations.flatMap(\.options).compactMap { option in
            switch option.subject {
            case let .collection(id):
                guard seen.insert(id).inserted, let c = state.collections.first(where: { $0.id == id }) else { return nil }
                return MappingConflictOption(id: id, name: c.name, icon: c.icon ?? "square.stack.3d.up")
            case let .customRule(id):
                guard seen.insert(id).inserted, let r = state.customRules.first(where: { $0.id == id }) else { return nil }
                return MappingConflictOption(id: id, name: r.displayTitle, icon: "pencil.circle")
            case .pack, .named:
                return nil
            }
        }
        guard !options.isEmpty else { return nil }
        return MappingConflictContext(explanation: presentations.map(\.explanation).joined(separator: "\n\n"), options: options)
    }

    /// What the user calls each party of a verdict.
    nonisolated static func nameLookup(_ state: AdmissionEngine.State) -> (AdmissionSubject) -> String {
        { subject in
            switch subject {
            case let .collection(id): state.collections.first { $0.id == id }?.name ?? "a rule collection"
            case let .customRule(id): state.customRules.first { $0.id == id }?.displayTitle ?? "a custom rule"
            case let .pack(id): PackRegistry.pack(id: id)?.name ?? id
            case let .named(name): name
            }
        }
    }

    // MARK: - Conflict Resolution

    struct RuleStateSnapshot: Equatable, Sendable {
        var collections: [RuleCollection]
        var customRules: [CustomRule]
    }

    /// Capture current collections/rules so an operation can be rolled back atomically.
    func snapshotRuleState() -> RuleStateSnapshot {
        RuleStateSnapshot(collections: ruleCollections, customRules: customRules)
    }

    /// Put memory back after a save that the files did not keep.
    func restore(_ snapshot: RuleStateSnapshot) {
        ruleCollections = snapshot.collections
        customRules = snapshot.customRules
        refreshLayerIndicatorState()
    }

    /// Restore state snapshot and attempt to re-apply previous config.
    @discardableResult
    func rollbackToSnapshot(_ snapshot: RuleStateSnapshot, userMessage: String, mutationPermit: ConfigurationOperationGate.Permit? = nil) async -> Bool {
        await withRuleMutation(using: mutationPermit, failure: false) { [self] permit in
            ruleCollections = snapshot.collections
            customRules = snapshot.customRules
            refreshLayerIndicatorState()

            let rollbackApplied = await regenerateConfigFromCollections(mutationPermit: permit)
            if rollbackApplied {
                onError?(userMessage)
            } else {
                onError?(String(localized: "\(userMessage) Automatic rollback failed. Please review your configuration."))
            }

            return rollbackApplied
        }
    }

    /// Give a rule its key by taking only that key out of the pack that had it.
    func leaveOutKey(of rule: CustomRule, from source: RuleConflictInfo.Source) -> Bool {
        guard case let .collection(collection) = source,
              let index = ruleCollections.firstIndex(where: { $0.id == collection.id }),
              let configuration = ruleCollections[index].configuration.leavingOut(rule.input) else { return false }
        let original = ruleCollections[index].configuration
        ruleCollections[index].configuration = configuration
        // The pack may also open a layer with this key, which leaving it out does not change.
        if let left = conflictInfo(for: rule), case let .collection(other) = left.source, other.id == collection.id {
            ruleCollections[index].configuration = original
            return false
        }
        return true
    }

    enum ConflictOutcome {
        case settled, unanswered, keptExisting
    }

    /// Settle everything that conflicts with a rule or pack about to be turned on, in memory.
    /// Each conflict is asked about, or the new one wins. The caller saves. Nothing stays
    /// turned off unless everything that can be turned off settles it: a clash with the
    /// Leader key is left for the save, which explains it.
    func settleConflicts(of new: RuleConflictInfo.Source, ignoring ids: Set<UUID> = [], newWins: Bool = false, keepsRestOfPack: Bool = false) async -> ConflictOutcome {
        let before = snapshotRuleState()
        while let conflict = conflictInfo(for: new, ignoring: ids) {
            if !newWins {
                let context = RuleConflictContext(newRule: new, existingRule: conflict.source, conflictingKeys: conflict.keys)
                let choice = await onConflictResolution?(context)
                guard choice == .keepNew else {
                    ruleCollections = before.collections
                    customRules = before.customRules
                    return choice == nil ? .unanswered : .keptExisting
                }
            }
            guard conflict.source.canBeDisabled else {
                ruleCollections = before.collections
                customRules = before.customRules
                break
            }
            AppLogger.shared.log("🔄 [RuleCollections] \(conflict.displayName) gives way on \(conflict.keys)")
            if newWins, keepsRestOfPack, case let .customRule(rule) = new, leaveOutKey(of: rule, from: conflict.source) { continue }
            await disableConflicting(conflict.source, regenerate: false)
        }
        return .settled
    }

    private func conflictInfo(for new: RuleConflictInfo.Source, ignoring ids: Set<UUID>) -> RuleConflictInfo? {
        switch new {
        case let .collection(collection): conflictInfo(for: collection, ignoringCollectionIDs: ids)
        case let .customRule(rule): conflictInfo(for: rule)
        case .named: nil
        }
    }

    /// Disable a conflicting rule source (collection or custom rule)
    ///
    /// When `regenerate` is false, this only updates in-memory state so callers can
    /// apply their intended change and regenerate once at the end.
    func disableConflicting(_ source: RuleConflictInfo.Source, regenerate: Bool = true) async {
        guard !regenerate else {
            switch source {
            case let .collection(collection):
                await toggleCollection(id: collection.id, isEnabled: false)
            case let .customRule(rule):
                await toggleCustomRule(id: rule.id, isEnabled: false)
            case let .named(name):
                AppLogger.shared.log("ℹ️ [RuleCollections] \(name) is not a rule and cannot be disabled from a conflict")
            }
            return
        }

        switch source {
        case let .collection(collection):
            guard let index = ruleCollections.firstIndex(where: { $0.id == collection.id }) else { return }
            ruleCollections[index].isEnabled = false
        case let .customRule(rule):
            guard let index = customRules.firstIndex(where: { $0.id == rule.id }) else { return }
            customRules[index].isEnabled = false
        case .named:
            break
        }
    }
}
