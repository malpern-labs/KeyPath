import Foundation
import KeyPathCore

package extension RuleBook {
    /// A command asking for one key cannot silently type its name as text.
    static func singleKey(_ key: String) -> String? {
        guard isKeySpelling(key) else { return nil }
        let canonical = KanataKeyConverter.convertToKanataKey(key)
        guard !KanataKeyConverter.convertToKanataSequence(canonical).hasPrefix("(macro ") else { return nil }
        if let known = BackendCapabilityProfile.shared.knowsKey(canonical) { return known ? canonical : nil }
        let supported = CustomRuleValidator.validKanataKeys.contains(canonical)
            || KanataKeyConverter.validKanataPassthrough.contains(canonical)
            || ["f21", "f22", "f23", "f24", "'", ";", ",", ".", "/", "-", "=", "[", "]", "\\", "`"].contains(canonical)
        return supported ? canonical : nil
    }

    static func canonicalOutput(_ key: String) -> String? {
        CustomRuleValidator.isSystemActionOutput(key) ? key : outputKey(key)
    }

    /// An exported keystroke can contain a sequence. Resolve a named key
    /// first so "left shift" stays one key, then validate each macro token.
    static func collectionOutput(_ raw: String) -> String? {
        if let named = canonicalOutput(raw) { return named }
        let tokens = raw.split(separator: " ")
        guard tokens.count > 1 else { return nil }
        let keys = tokens.compactMap { outputKey(String($0)) }
        return keys.count == tokens.count ? keys.joined(separator: " ") : nil
    }

    static func outputKey(_ key: String) -> String? {
        if let canonical = singleKey(key) { return canonical }
        var rest = key[...]
        var seen = Set<String>()
        while let prefix = ["M-", "A-", "C-", "S-", "RA-", "RM-", "RC-", "RS-", "AG-"].first(where: { rest.prefix($0.count).uppercased() == $0 }) {
            guard seen.insert(prefix == "AG-" ? "RA-" : prefix).inserted else { return nil }
            rest = rest.dropFirst(prefix.count)
            if singleKey(String(rest)) != nil { return KanataKeyConverter.convertToKanataKey(key) }
        }
        return nil
    }

    static func validateInput(_ input: String) throws {
        func validKey(_ key: String) -> Bool {
            RuleBook.singleKey(key) != nil
        }
        guard hasCleanEdges(input) else {
            throw EnsureValidationError(message: "Invalid input key.")
        }
        let chord = KanataKeyConverter.chordKeys(in: input)
        let keys = chord ?? [input]
        guard keys.allSatisfy(validKey), !RuleBook.hasRepeatedMember(keys) else {
            throw EnsureValidationError(message: "Invalid input key or chord.")
        }
    }

    /// Shift forks split on spaces. Expressions like a system push-message
    /// would become several macro tokens, even when valid as a tap action.
    static func supportsShiftOutput(_ output: String) -> Bool {
        let tokens = output.split(separator: " ")
        return !tokens.isEmpty && tokens.allSatisfy { outputKey(KanataConfiguration.forkToken(String($0))) != nil }
    }

    /// Treat the decoder and generator as part of the edit contract. A chord
    /// emits a single action. The behavior renderer runs before the Shift fork.
    static func validateOutput(_ rule: CustomRule, includingDisabled: Bool = false) throws {
        guard rule.isEnabled || includingDisabled else { return }
        try validateOutput(rule.asKeyMapping())
    }

    static func validateOutput(_ rule: KeyMapping) throws {
        let shifted = rule.requiresFork
        if KanataKeyConverter.chordKeys(in: rule.input) != nil,
           rule.behavior != nil || shifted || rule.deviceOverrides?.isEmpty == false
        {
            throw EnsureValidationError(message: String(localized: "Chords support one action without hold, Shift or device overrides."))
        }
        if let alternate = rule.shiftedOutput {
            guard supportsShiftOutput(alternate) else {
                throw EnsureValidationError(message: "Shift requires a key, shortcut or key sequence.")
            }
            guard rule.behavior == nil, case .keystroke = rule.action, supportsShiftOutput(rule.action.kanataOutput) else {
                throw EnsureValidationError(message: String(localized: "Remove the Shift override before assigning a behavior or structured action."))
            }
        }
    }

    /// Admission and both renderings of a collection edit must resolve the
    /// leader and the matching activator rows together.
    struct CollectionInputs {
        package let collections: [RuleCollection]
        package let reconciled: LeaderKeyPreference?

        package init(_ source: [RuleCollection], current: LeaderKeyPreference) {
            reconciled = LeaderKeyPreference.reconciled(from: source, current: current)
            let effective = reconciled ?? current
            if let leader = source.first(where: { $0.id == RuleCollectionIdentifier.leaderKey }),
               leader.isEnabled, leader.configuration.singleKeyPickerConfig?.selectedOutput != nil
            {
                collections = LeaderKeyPreference.reconcileLeaderActivators(in: source, key: effective.key, targetLayer: effective.targetLayer)
            } else { collections = source }
        }
    }

    /// All owners remain in the admission check, including enabled aliases and
    /// pack contributions. Attribute conflicts by ID so identical titles cannot
    /// hide a newly invalid edit.
    struct Owners: Sendable {
        let collections: [RuleCollection]
        let leader: LeaderKeyPreference
        let appKeys: Set<String>

        init(collections: [RuleCollection], currentLeader: LeaderKeyPreference, apps: [AppKeymap]) {
            let inputs = CollectionInputs(collections, current: currentLeader)
            leader = inputs.reconciled ?? currentLeader
            self.collections = inputs.collections.filter { $0.id != RuleCollectionIdentifier.neovimTerminal }
            appKeys = Self.activeAppKeys(apps)
        }

        private static func activeAppKeys(_ apps: [AppKeymap]) -> Set<String> {
            Set(apps.filter(\.mapping.isEnabled).flatMap {
                $0.overrides.map { KanataKeyConverter.convertToKanataKey($0.inputKey) }
            })
        }

        func validateNewAppClaims(previous: [AppKeymap], rules: [CustomRule]) throws {
            let added = appClaims(excluding: Self.activeAppKeys(previous))
            guard let claim = added.first else { return }
            let conflicts = AdmissionEngine.mappingConflicts(
                in: rules.asRuleCollections() + collections + added, leaderKey: leader, involving: claim.id
            )
            guard conflicts.isEmpty else { throw KeyPathError.configuration(.mappingConflicts(conflicts: conflicts)) }
        }

        func appClaims(excluding existing: Set<String> = []) -> [RuleCollection] {
            let appKeys = appKeys.subtracting(existing)
            guard !appKeys.isEmpty else { return [] }
            return [RuleCollection(name: String(localized: "App-Specific Rules"), summary: "", category: .custom,
                                   mappings: appKeys.sorted().map { KeyMapping(input: $0, action: .keystroke(key: $0)) }, isEnabled: true)]
        }

        func appConflict(for rule: CustomRule) -> KeyPathError.MappingConflictInfo? {
            guard rule.isEnabled, RuleBook.layerName(rule.targetLayer) == "base",
                  appKeys.contains(KanataKeyConverter.convertToKanataKey(rule.input)) else { return nil }
            return .init(inputKey: rule.input, layer: "base",
                         conflictingCollections: [rule.displayTitle, String(localized: "App-Specific Rules")])
        }

        func conflicts(for rule: CustomRule, in rules: [CustomRule]) -> [KeyPathError.MappingConflictInfo] {
            let all = rules.asRuleCollections() + collections
            var result = AdmissionEngine.mappingConflicts(
                in: all, leaderKey: leader, involving: rule.id
            )
            if let conflict = appConflict(for: rule) { result.append(conflict) }
            if let keys = KanataKeyConverter.chordKeys(in: rule.input),
               SequencesConfig.active(in: all, leader: leader) != nil,
               keys.map(KanataKeyConverter.convertToKanataKey).contains(KanataKeyConverter.convertToKanataKey(leader.key))
            {
                result.append(.init(inputKey: rule.input, layer: rule.targetLayer.kanataName,
                                    conflictingCollections: [rule.displayTitle, String(localized: "Leader Key")]))
            }
            return result
        }
    }

    /// Reject newly shadowed slots at the mutation boundary. Loading a file
    /// with an existing overlap must still allow it to be edited and repaired.
    static func validateOwnerChange(from before: [RuleCollection], to after: [RuleCollection], previousRules: [CustomRule], rules: [CustomRule],
                                    previousLeader: LeaderKeyPreference, leader: LeaderKeyPreference, directory: URL) async throws
    {
        guard before != after || previousRules != rules || previousLeader != leader else { return }
        let apps = try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).loadForMutation()
        struct Claim: Hashable {
            let key: String
            let layer: String
            let owner: AdmissionSubject
        }
        func claims(_ collections: [RuleCollection], _ rules: [CustomRule], _ leader: LeaderKeyPreference) -> Set<Claim> {
            let owners = Owners(collections: collections, currentLeader: leader, apps: apps)
            guard let alias = owners.appClaims().first else { return [] }
            var result = Set<Claim>()
            for verdict in AdmissionEngine.conflicts(in: rules.asRuleCollections() + owners.collections + [alias], leaderKey: owners.leader) {
                guard case let .conflict(key, layer, parties, _) = verdict.reason, parties.contains(.collection(alias.id)) else { continue }
                for party in parties where party != .collection(alias.id) {
                    result.insert(Claim(key: key, layer: layer, owner: party))
                }
            }
            return result
        }
        let proposed = claims(after, rules, leader)
        guard !proposed.isEmpty else { return }
        let added = proposed.subtracting(claims(before, previousRules, previousLeader))
        guard !added.isEmpty else { return }
        let owners = Owners(collections: after, currentLeader: leader, apps: apps)
        guard let alias = owners.appClaims().first else { return }
        let conflicts = AdmissionEngine.mappingConflicts(in: rules.asRuleCollections() + owners.collections + [alias], leaderKey: owners.leader, involving: alias.id)
            .filter { conflict in added.contains { $0.key == conflict.inputKey && $0.layer == conflict.layer } }
        throw KeyPathError.configuration(.mappingConflicts(conflicts: conflicts))
    }

    static func validateAppOwnership(_ rule: CustomRule, directory: URL) async throws {
        guard rule.isEnabled, layerName(rule.targetLayer) == "base" else { return }
        let apps = try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).loadForMutation()
        if let conflict = Owners(collections: [], currentLeader: .default, apps: apps).appConflict(for: rule) {
            throw KeyPathError.configuration(.mappingConflicts(conflicts: [conflict]))
        }
    }

    private static func checkedAction(_ action: KeyAction) throws -> KeyAction {
        guard case let .keystroke(raw) = action else { return action }
        guard let key = collectionOutput(raw) else { throw EnsureValidationError(message: "Invalid keystroke: \(raw)") }
        return .keystroke(key: key)
    }

    static func checkedBehavior(_ behavior: MappingBehavior?) throws -> MappingBehavior? {
        switch behavior {
        case var .dualRole(dual):
            dual.tapAction = try checkedAction(dual.tapAction)
            dual.holdAction = try checkedAction(dual.holdAction)
            return .dualRole(dual)
        case var .tapOrTapDance(.tapDance(dance)):
            for index in dance.steps.indices {
                dance.steps[index].action = try checkedAction(dance.steps[index].action)
            }
            return .tapOrTapDance(.tapDance(dance))
        case var .chord(chord):
            chord.output = try checkedAction(chord.output)
            return .chord(chord)
        case let .macro(macro):
            if let problem = macro.validationErrors.first { throw EnsureValidationError(message: problem) }
            return behavior
        case .tapOrTapDance(.tap), nil: return behavior
        }
    }

    static func normalized(_ proposed: CustomRule) throws -> CustomRule {
        var rule = proposed
        rule.action = try checkedAction(rule.action)
        rule.behavior = try checkedBehavior(rule.behavior)
        rule.deviceOverrides = try rule.deviceOverrides?.map {
            try DeviceKeyOverride(deviceHash: $0.deviceHash, output: checkedAction($0.output), behavior: checkedBehavior($0.behavior))
        }
        if let alternate = rule.shiftedOutput, let key = RuleBook.outputKey(alternate) { rule.shiftedOutput = key }
        return rule
    }

    /// Editing an array preserves the order of untouched rules. Resolution
    /// runs against the staged array so a batch can address a new slot twice.
    struct Edit {
        let original: [CustomRule]
        let owners: Owners?
        private(set) var rules: [CustomRule]

        init(_ rules: [CustomRule], owners: Owners?) throws {
            guard Set(rules.map(\.id)).count == rules.count else {
                throw EnsureValidationError(message: "Duplicate rule IDs. Repair CustomRules.json before editing.")
            }
            original = rules
            self.rules = rules
            self.owners = owners
        }

        func resolve(_ input: String, layer: RuleCollectionLayer? = nil, repairing: Bool = false) throws -> Entry? {
            let selection = RuleBook(rules).resolve(input, layer: layer, repairing: repairing)
            guard !selection.malformedInput else {
                throw EnsureValidationError(message: "Invalid input key or chord.")
            }
            return selection.editable
        }

        mutating func assign(_ proposed: CustomRule, replacing index: Int?, includingDisabled: Bool = false) throws {
            let rule = try proposed.isEnabled || includingDisabled ? RuleBook.normalized(proposed) : proposed
            try RuleBook.validateOutput(rule, includingDisabled: includingDisabled)
            var candidate = rules
            if let index { candidate[index] = rule } else { candidate.append(rule) }
            if let owners, rule.isEnabled {
                let conflicts = owners.conflicts(for: rule, in: candidate)
                guard conflicts.isEmpty else {
                    throw CLICollectionConflictError(input: rule.input, conflicts: conflicts, ruleName: rule.displayTitle)
                }
            }
            rules = candidate
        }

        mutating func remove(at index: Int) {
            rules.remove(at: index)
        }
    }
}
