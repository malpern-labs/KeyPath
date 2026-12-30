import Foundation
import KeyPathCore

public struct RulesFacade: Sendable {
    private let store: CustomRulesStore
    private var isolatedGate: ConfigurationOperationGate?
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit)?
    /// All writers use the collections next to their own rules unless a test supplies them.
    private let collectionLoader: @Sendable () async throws -> [RuleCollection]

    private static func collectionLoader(for store: CustomRulesStore) -> @Sendable () async throws -> [RuleCollection] {
        {
            let directory = await store.persistenceURL.deletingLastPathComponent()
            return try await RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")).loadCollectionsForEditing()
        }
    }

    public init() {
        store = .shared
        admission = nil
        collectionLoader = Self.collectionLoader(for: store)
    }

    package init(configDirectory: URL, gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit) {
        store = CustomRulesStore(fileURL: configDirectory.appendingPathComponent("CustomRules.json"))
        admission = (gate, permit)
        collectionLoader = Self.collectionLoader(for: store)
    }

    package init(store: CustomRulesStore, isolatedGate: ConfigurationOperationGate? = nil) {
        self.isolatedGate = isolatedGate
        self.store = store
        admission = nil
        collectionLoader = Self.collectionLoader(for: store)
    }

    package init(store: CustomRulesStore, isolatedGate: ConfigurationOperationGate? = nil, collectionLoader: @escaping @Sendable () async throws -> [RuleCollection]) {
        self.isolatedGate = isolatedGate
        self.store = store
        admission = nil
        self.collectionLoader = collectionLoader
    }

    /// Editing requires a single unambiguous record, including disabled rules.
    /// Refuse when admission recognizes an alias the store cannot address.
    private static func editIndex(for input: String, layer: RuleCollectionLayer, in rules: [CustomRule]) throws -> Int? {
        let key = AdmissionEngine.bindingInput(input)
        let normalized = AdmissionEngine.bindingInput(CustomRuleValidator.normalizeKey(input))
        guard normalized == key, KanataKeyConverter.isSameKey(input, key) else { throw CLIConflictError(input: input, ambiguous: true) }
        var index: Int?
        for (i, rule) in rules.enumerated() {
            let sameBinding = AdmissionEngine.bindingInput(rule.input) == key
            let sameAlias = AdmissionEngine.bindingInput(CustomRuleValidator.normalizeKey(rule.input)) == key
            guard sameBinding == sameAlias, sameBinding == rule.isForKey(input) else { throw CLIConflictError(input: input, ambiguous: true) }
            if sameBinding {
                guard index == nil, rule.targetLayer == layer else { throw CLIConflictError(input: input, ambiguous: true) }
                index = i
            }
        }
        return index
    }

    /// Validate the final rule, including any values inherited by a merge.
    private static func validateEdit(_ edited: CustomRule) throws {
        let layer = edited.targetLayer.kanataName
        guard !layer.isEmpty, !SequenceDefinition.isPathLayer(layer),
              layer.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Invalid or reserved layer name."]))
        }
        if let shifted = edited.shiftedOutput {
            guard edited.behavior == nil, case .keystroke = edited.action else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Shifted output requires a simple keystroke."]))
            }
            try EnsureSpec.validateKeys([shifted])
        }
        var outputs = [edited.action]
        switch edited.behavior {
        case let .dualRole(dual):
            guard dual.isValid else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Invalid tap-hold behavior."]))
            }
            try EnsureSpec.validateTimeout(dual.tapTimeout)
            try EnsureSpec.validateTimeout(dual.holdTimeout)
            if let idle = dual.requirePriorIdleOverrideMs, idle != 0 { try EnsureSpec.validateTimeout(idle) }
            try EnsureSpec.validateKeys(dual.customTapKeys)
            outputs += [dual.tapAction, dual.holdAction]
        case let .tapOrTapDance(.tapDance(dance)):
            guard dance.isValid else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Tap dance needs a positive window and a non-empty step."]))
            }
            try EnsureSpec.validateTimeout(dance.windowMs)
            outputs += dance.steps.map(\.action)
        case let .macro(macro):
            guard macro.isValid else {
                throw KeyPathError.configuration(.validationFailed(errors: macro.validationErrors))
            }
            if macro.source == .keys { try EnsureSpec.validateKeys(macro.outputs) }
        case .chord:
            throw KeyPathError.configuration(.validationFailed(errors: ["A chord requires multiple input keys. Use the Rules editor."]))
        case .tapOrTapDance(.tap), nil:
            break
        }
        try EnsureSpec.validateKeys([AdmissionEngine.bindingInput(edited.input)] + outputs.compactMap {
            if case let .keystroke(key) = $0 { return key }
            return nil
        })
    }

    /// Subtract only unrelated conflicts. Even a same-title replacement must
    /// recheck its slot, so leave the edited record out of the baseline.
    private func collectionConflicts(
        in rules: [CustomRule], editedIndex: Int
    ) async throws -> [KeyPathError.MappingConflictInfo] {
        try Self.validateEdit(rules[editedIndex])
        let loaded = try await collectionLoader()
        let current = isolatedGate != nil ? LeaderKeyPreference.default : LeaderKeyPreference(persistedData: RecoverableRuleWrite.PreferenceDefaults.canonical
            .data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key))
        let leader = LeaderKeyPreference.reconciled(from: loaded, current: current) ?? current
        // Reconciliation saves the preference alone. Stored activators still claim their keys on reload.
        let collections = ConfigurationService.globalCollections(loaded)
        // Custom rules first, exactly as generateConfiguration orders them.
        let after = AdmissionEngine.mappingConflicts(in: rules.asRuleCollections() + collections, leaderKey: leader)
        guard !after.isEmpty else { return [] }
        var baselineRules = rules
        baselineRules.remove(at: editedIndex)
        let before = Set(
            AdmissionEngine.mappingConflicts(in: baselineRules.asRuleCollections() + collections, leaderKey: leader).map(\.description)
        )
        return after.filter { !before.contains($0.description) }
    }

    private func withMutation<Result: Sendable>(
        _ body: @Sendable () async throws -> Result
    ) async throws -> Result {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? isolatedGate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            try RecoverableRuleWrite.requireCommittedCustomRules(in: directory)
            return try await body()
        }
    }

    public func loadCustomRules() async -> [CLICustomRule] {
        let rules = await store.loadRules()
        return rules.map { CLICustomRule(input: $0.input, output: $0.action.outputString, behavior: $0.behavior.map(Self.describeBehavior)) }
    }

    static func describeBehavior(_ behavior: MappingBehavior) -> String {
        switch behavior {
        case let .dualRole(d):
            "tap-hold: tap=\(d.tapActionString), hold=\(d.holdActionString), timeout=\(d.tapTimeout)ms"
        case .tapOrTapDance(.tap):
            "tap"
        case let .tapOrTapDance(.tapDance(td)):
            "tap-dance: \(td.steps.map(\.actionString).joined(separator: ", "))"
        case let .macro(m):
            "macro: \(m.text ?? m.outputs.joined(separator: " "))"
        case let .chord(c):
            "chord: \(c.keys.joined(separator: "+")) → \(c.outputString)"
        }
    }

    @discardableResult
    public func addSimpleRemap(input: String, output: String) async throws -> Bool {
        try await ensureRules([.init(input: input, output: output)], dryRun: false).first != .created
    }

    @discardableResult
    public func addTapHoldRemap(input: String, tap: String, hold: String, timeout: Int = 200) async throws -> Bool {
        try await ensureRules([.init(input: input, output: tap, hold: hold, timeout: timeout)], dryRun: false).first != .created
    }

    package enum EnsureChange: Sendable { case created, updated, unchanged }

    package func ensureRules(_ specs: [EnsureSpec], dryRun: Bool) async throws -> [EnsureChange] {
        try await withMutation {
            var rules = try await store.loadForMutation()
            var changes: [EnsureChange] = []
            var seen = Set<String>()
            for spec in specs {
                try spec.validate()
                let action = KeyAction.keystroke(key: spec.output)
                let behavior = spec.hold.map { MappingBehavior.dualRole(DualRoleBehavior(
                    tapAction: action, holdAction: .keystroke(key: $0), tapTimeout: spec.timeout
                )) }
                let index = try Self.editIndex(for: spec.input, layer: .base, in: rules) ?? rules.endIndex
                if index < rules.endIndex {
                    let prior = rules[index]
                    guard prior.deviceOverrides == nil, prior.shiftedOutput == nil, prior.packSource == nil,
                          prior.behavior == nil || prior.behavior == behavior
                    else {
                        throw CLIConflictError(input: spec.input)
                    }
                    rules[index].action = action
                    rules[index].behavior = behavior
                    rules[index].isEnabled = true
                    changes.append(prior == rules[index] ? .unchanged : .updated)
                } else {
                    rules.append(CustomRule(input: spec.input, action: action, behavior: behavior))
                    changes.append(.created)
                }
                guard seen.insert(AdmissionEngine.bindingInput(spec.input)).inserted || changes.last == .unchanged else {
                    throw CLIConflictError(input: spec.input)
                }
                let conflicts = try await collectionConflicts(in: rules, editedIndex: index)
                guard conflicts.isEmpty else {
                    throw CLICollectionConflictError(input: spec.input, conflicts: conflicts, ruleName: rules[index].displayTitle)
                }
            }
            if !dryRun, changes.contains(where: { $0 != .unchanged }) {
                try await store.saveRules(rules)
            }
            return changes
        }
    }

    public func addRule(
        input: String,
        action: KeyAction,
        behavior: MappingBehavior? = nil,
        shiftedOutput: String? = nil,
        title: String? = nil,
        notes: String? = nil,
        targetLayer: String? = nil,
        deviceOverrides: [DeviceKeyOverride]? = nil,
        onConflict: CLIConflictStrategy = .fail,
        dryRun: Bool = false
    ) async throws -> RuleAddResult {
        if shiftedOutput != nil, onConflict == .merge {
            throw KeyPathError.configuration(.validationFailed(errors: ["--shifted cannot be combined with --on-conflict merge."]))
        }
        return try await withMutation {
            var rules = try await store.loadForMutation()
            let layer = RuleCollectionLayer(kanataName: (targetLayer ?? "base").lowercased())
            let existingIndex = try Self.editIndex(for: input, layer: layer, in: rules)
            if let existingIndex {
                switch onConflict {
                case .fail:
                    throw CLIConflictError(input: input)
                case .skip:
                    return .skipped
                case .replace:
                    rules.remove(at: existingIndex)
                case .merge:
                    let existing = rules[existingIndex]
                    let merged = try Self.mergeRules(existing: existing, newAction: action, newBehavior: behavior)
                    rules[existingIndex] = merged
                    let conflicts = try await collectionConflicts(in: rules, editedIndex: existingIndex)
                    if !conflicts.isEmpty {
                        throw CLICollectionConflictError(
                            input: input, conflicts: conflicts, ruleName: merged.displayTitle
                        )
                    }
                    if !dryRun { try await store.saveRules(rules) }
                    return .merged(CLIRuleDetail(from: merged))
                }
            }

            let rule = CustomRule(
                title: title ?? "",
                input: input,
                action: action,
                shiftedOutput: shiftedOutput,
                notes: notes,
                behavior: behavior,
                targetLayer: layer,
                deviceOverrides: deviceOverrides
            )
            rules.append(rule)

            // A key an enabled collection already claims cannot be taken by a custom
            // rule: config generation refuses the whole file rather than silently
            // picking a winner. Refuse here, before anything is written, so the CLI
            // never reports a rule as created that can never be applied.
            let conflicts = try await collectionConflicts(in: rules, editedIndex: rules.count - 1)
            if !conflicts.isEmpty {
                if onConflict == .skip {
                    return .skipped
                }
                throw CLICollectionConflictError(
                    input: input, conflicts: conflicts, ruleName: rule.displayTitle
                )
            }

            if !dryRun { try await store.saveRules(rules) }

            let detail = CLIRuleDetail(from: rule)
            return existingIndex != nil ? .replaced(detail) : .created(detail)
        }
    }

    public func listRules(enabledOnly: Bool = false) async -> [CLIRuleDetail] {
        await store.listRules(enabledOnly: enabledOnly)
    }

    public func showRule(input: String) async -> CLIRuleDetail? {
        await store.showRule(input: input)
    }

    public func removeRemap(input: String) async throws -> Bool {
        try await withMutation {
            var rules = await store.loadRules()
            let before = rules.count
            rules.removeAll { $0.isForKey(input) }
            if rules.count == before {
                return false
            }
            try await store.saveRules(rules)
            return true
        }
    }

    public func enableRule(input: String) async throws -> String? {
        try await withMutation {
            var rules = await store.loadRules()
            guard let index = rules.firstIndex(where: { $0.isForKey(input) }) else {
                return nil
            }
            rules[index].isEnabled = true
            try await store.saveRules(rules)
            return rules[index].displayTitle
        }
    }

    public func disableRule(input: String) async throws -> String? {
        try await withMutation {
            var rules = await store.loadRules()
            guard let index = rules.firstIndex(where: { $0.isForKey(input) }) else {
                return nil
            }
            rules[index].isEnabled = false
            try await store.saveRules(rules)
            return rules[index].displayTitle
        }
    }

    package static func mergeRules(existing: CustomRule, newAction: KeyAction, newBehavior: MappingBehavior?) throws -> CustomRule {
        let existingIsSimple = existing.behavior == nil
        let newIsSimple = newBehavior == nil

        if existingIsSimple, newIsSimple {
            throw CLIMergeError(
                input: existing.input,
                reason: "both rules are simple remaps with different outputs — ambiguous"
            )
        }

        var merged = existing

        if existingIsSimple, case let .dualRole(newDual) = newBehavior {
            merged.behavior = .dualRole(DualRoleBehavior(
                tapAction: existing.action,
                holdAction: newDual.holdAction,
                tapTimeout: newDual.tapTimeout,
                holdTimeout: newDual.holdTimeout,
                activateHoldOnOtherKey: newDual.activateHoldOnOtherKey
            ))
            merged.action = existing.action
            return merged
        }

        if case var .dualRole(existingDual) = existing.behavior, newIsSimple {
            existingDual.tapAction = newAction
            merged.behavior = .dualRole(existingDual)
            merged.action = newAction
            return merged
        }

        if case let .dualRole(existingDual) = existing.behavior,
           case let .dualRole(newDual) = newBehavior
        {
            merged.behavior = .dualRole(DualRoleBehavior(
                tapAction: newDual.tapAction,
                holdAction: newDual.holdAction,
                tapTimeout: newDual.tapTimeout,
                holdTimeout: existingDual.holdTimeout,
                activateHoldOnOtherKey: newDual.activateHoldOnOtherKey
            ))
            merged.action = newDual.tapAction
            return merged
        }

        throw CLIMergeError(
            input: existing.input,
            reason: "incompatible behavior types cannot be merged"
        )
    }
}

// MARK: - Rule Types

public struct CLICustomRule: Codable, Sendable {
    public let input: String
    public let output: String
    public let behavior: String?
}

public enum RuleAddResult: Codable, Sendable {
    case created(CLIRuleDetail)
    case replaced(CLIRuleDetail)
    case merged(CLIRuleDetail)
    case skipped

    private enum CodingKeys: String, CodingKey {
        case status
        case rule
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "created":
            self = try .created(container.decode(CLIRuleDetail.self, forKey: .rule))
        case "replaced":
            self = try .replaced(container.decode(CLIRuleDetail.self, forKey: .rule))
        case "merged":
            self = try .merged(container.decode(CLIRuleDetail.self, forKey: .rule))
        case "skipped":
            self = .skipped
        default:
            throw DecodingError.dataCorruptedError(forKey: .status, in: container, debugDescription: "Unknown status: \(status)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .created(rule):
            try container.encode("created", forKey: .status)
            try container.encode(rule, forKey: .rule)
        case let .replaced(rule):
            try container.encode("replaced", forKey: .status)
            try container.encode(rule, forKey: .rule)
        case let .merged(rule):
            try container.encode("merged", forKey: .status)
            try container.encode(rule, forKey: .rule)
        case .skipped:
            try container.encode("skipped", forKey: .status)
        }
    }
}

public enum CLIConflictStrategy: String, Sendable {
    case fail
    case replace
    case skip
    case merge
}

public struct CLIMergeError: Error, CustomStringConvertible {
    public let input: String
    public let reason: String
    public var description: String {
        "Cannot merge rules for '\(input)': \(reason)"
    }
}

public struct CLIConflictError: Error, CustomStringConvertible {
    public let input: String
    package var ambiguous = false
    public var description: String {
        if ambiguous { return "Cannot identify a unique key and layer for '\(input)'" }
        return "Rule already exists for '\(input)'"
    }
}

/// The requested key is already claimed by an enabled rule collection (either one of
/// its mappings or its momentary layer activator). Config generation refuses to build
/// a file with two owners for one key, so the rule is rejected before it is persisted
/// rather than written and then rejected by every subsequent `apply`.
public struct CLICollectionConflictError: Error, CustomStringConvertible {
    public let input: String
    public let conflicts: [KeyPathError.MappingConflictInfo]
    /// Display name the rejected rule would have had as a collection. Custom rules
    /// appear in the conflict as a collection named after their display title, so it
    /// is filtered out of `collectionNames` — the user does not need to be told their
    /// own pending rule is one of the claimants.
    public let ruleName: String

    public init(input: String, conflicts: [KeyPathError.MappingConflictInfo], ruleName: String = "") {
        self.input = input
        self.conflicts = conflicts
        self.ruleName = ruleName
    }

    /// Names of the collections claiming the key, excluding the pending custom rule.
    public var collectionNames: [String] {
        var seen = Set<String>()
        return conflicts.flatMap(\.conflictingCollections)
            .filter { $0 != ruleName && seen.insert($0).inserted }
    }

    public var explanation: String {
        conflicts.map(\.userExplanation).joined(separator: "\n\n")
    }

    public var description: String {
        "Key '\(input)' is already used by \(collectionNames.joined(separator: ", "))"
    }
}

package struct EnsureSpec: Codable, Sendable {
    package let input: String
    package let output: String
    package let hold: String?
    package let timeout: Int

    fileprivate func validate() throws {
        try Self.validateKeys([input, output, hold].compactMap { $0 })
        if hold != nil { try Self.validateTimeout(timeout) }
    }

    package static func validateTimeout(_ timeout: Int) throws {
        guard (1 ... 65535).contains(timeout) else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Invalid timeout."]))
        }
    }

    fileprivate static func validateKeys(_ keys: [String]) throws {
        for key in keys {
            guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  KanataKeyConverter.convertToKanataKey(key) == key,
                  KanataKeyConverter.convertToKanataSequence(key) == key,
                  CustomRuleValidator.validKanataKeys.contains(key),
                  BackendCapabilityProfile.shared.knowsKey(key) != false,
                  key == "caps" || BackendCapabilityProfile.shared.canEmit(kanataKey: key)
            else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Use a supported canonical key name: \(key)"]))
            }
        }
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(input: values.decode(String.self, forKey: .input),
                      output: values.decode(String.self, forKey: .output),
                      hold: values.decodeIfPresent(String.self, forKey: .hold),
                      timeout: values.decodeIfPresent(Int.self, forKey: .timeout) ?? 200)
    }

    package init(input: String, output: String, hold: String? = nil, timeout: Int = 200) {
        self.input = input
        self.output = output
        self.hold = hold
        self.timeout = timeout
    }
}
