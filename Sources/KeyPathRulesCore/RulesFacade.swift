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

    package init(store: CustomRulesStore, isolatedGate: ConfigurationOperationGate? = nil, collectionLoader: @escaping @Sendable () async -> [RuleCollection]) {
        self.store = store
        admission = nil
        self.isolatedGate = isolatedGate
        self.collectionLoader = collectionLoader
    }

    private func generationCollections() async throws -> ([RuleCollection], LeaderKeyPreference) {
        let current = isolatedGate != nil ? LeaderKeyPreference.default : LeaderKeyPreference(persistedData:
            RecoverableRuleWrite.PreferenceDefaults.canonical.data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key))
        let (resolved, change) = try await LeaderKeyPreference.effectiveInputs(collectionLoader(), current: current)
        return (resolved, change ?? current)
    }

    /// Conflicts that `rules` introduce against the enabled collections, relative to
    /// `baselineRules`. Pre-existing conflicts between collections are subtracted so a
    /// store that is already in a bad state does not block an unrelated rule.
    private func collectionConflicts(
        adding rules: [CustomRule], baseline baselineRules: [CustomRule], checkingEnsureInputs: Bool = false
    ) async throws -> [KeyPathError.MappingConflictInfo] {
        let (resolved, leaderKey) = try await generationCollections()
        let collections = ConfigurationService.globalCollections(resolved)
        if checkingEnsureInputs {
            let leader = leaderKey
            if leader.enabled { try EnsureSpec.validateInput(leader.key) }
            for collection in collections where collection.isEnabled {
                if let activator = collection.momentaryActivator, activator.input.lowercased() != "hyper" {
                    try EnsureSpec.validateInput(activator.input)
                }
                for mapping in KanataConfiguration.effectiveMappings(for: collection) {
                    try EnsureSpec.validateInput(mapping.input)
                }
            }
        }
        // Custom rules first, exactly as generateConfiguration orders them.
        let after = AdmissionEngine.mappingConflicts(in: rules.asRuleCollections() + collections, leaderKey: leaderKey)
        // Only the custom mappings change here. Use the generator's chord check
        // without introducing unrelated app overrides into a global rule edit.
        try KanataConfiguration.validateSequences(rules.asRuleCollections() + collections, leader: leaderKey, appSpecificKeys: [])
        guard !after.isEmpty else { return [] }
        let before = Set(
            AdmissionEngine.mappingConflicts(in: baselineRules.asRuleCollections() + collections, leaderKey: leaderKey).map(\.description)
        )
        return after.filter { !before.contains($0.description) }
    }

    private func withMutation<Result: Sendable>(
        _ body: @Sendable () async throws -> Result
    ) async throws -> Result {
        if let admission {
            return try await admission.gate.withOperation(using: admission.permit) { _ in
                try await body()
            }
        }
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = isolatedGate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation { _ in try await body() }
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

    /// Single requests, batches and previews all check the same in-memory edit.
    /// A rejected row must never leave an earlier row on disk.
    package func ensureRules(_ specs: [EnsureSpec], dryRun: Bool) async throws -> [EnsureChange] {
        try await ensureForCommand(specs, dryRun: dryRun).changes
    }

    package struct EnsureResult: Sendable {
        package let changes: [EnsureChange]
        package let revision: CustomRulesStore.Revision
    }

    private func mutationSources() async throws -> (URL, ConfigurationService, [String: URL]) {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        try RecoverableRuleWrite.requireCommittedRules(in: directory)
        let service = await MainActor.run { ConfigurationService(configDirectory: directory.path) }
        let files = await ["customRules": store.persistenceURL, "collections": directory.appendingPathComponent("RuleCollections.json"),
                           "config": directory.appendingPathComponent("keypath.kbd"), "fingerprint": directory.appendingPathComponent("keypath-config.fingerprint"),
                           "appKeymaps": directory.appendingPathComponent("AppKeymaps.json"), "appInclude": directory.appendingPathComponent("keypath-apps.kbd"),
                           "deviceSelection": directory.appendingPathComponent("DeviceSelection.json")]
        return (directory, service, files)
    }

    package func ensureForCommand(_ specs: [EnsureSpec], dryRun: Bool) async throws -> EnsureResult {
        try await withMutation {
            let (directory, service, files) = try await mutationSources()
            let before = try await service.snapshotRuleFiles(files)
            try await service.requireManagedEnsureSource(before["config"], fingerprint: before["fingerprint"])
            let original = try await store.rulesForEdit(snapshot: before["customRules"])
            // A legacy spelling outside our input vocabulary might already
            // own the requested physical key. Never guess when saving.
            for rule in original where rule.targetLayer == .base {
                try EnsureSpec.validateInput(rule.input)
            }
            var rules = original
            var changes: [EnsureChange] = []
            var seen = Set<String>()
            for spec in specs {
                try spec.validateKeys()
                let binding = AdmissionEngine.bindingInput(spec.input)
                let indices = rules.indices.filter { AdmissionEngine.bindingInput(rules[$0].input) == binding }
                guard indices.count <= 1, indices.allSatisfy({ rules[$0].targetLayer == .base }) else { throw CLIConflictError(input: spec.input) }
                let index = indices.first ?? rules.endIndex
                let existing = indices.first.map { rules[$0] }
                guard existing?.deviceOverrides?.isEmpty != false, existing?.shiftedOutput == nil else { throw CLIConflictError(input: spec.input) }
                if let existing {
                    // Ensure cannot represent advanced actions or choose a
                    // spelling the other CLI commands cannot find again.
                    guard existing.isForKey(spec.input), EnsureSpec.supports(existing.action) else { throw CLIConflictError(input: spec.input) }
                    if let behavior = existing.behavior {
                        guard case let .dualRole(dual) = behavior, EnsureSpec.supports(dual.tapAction),
                              EnsureSpec.supports(dual.holdAction) else { throw CLIConflictError(input: spec.input) }
                    }
                }
                let action = spec.action(spec.output)
                let behavior: MappingBehavior? = try spec.hold.map { key in
                    if case var .dualRole(dual) = existing?.behavior {
                        // Opposite-hand variants render only holdTimeout. A tap
                        // timeout would have no effect, and changing hold is unsafe.
                        if !dual.useReleaseOrder, dual.useOppositeHand || dual.useOppositeHandRelease {
                            throw KeyPathError.configuration(.validationFailed(errors: ["Edit opposite-hand timing in Rules before using --hold."]))
                        }
                        dual.tapAction = spec.action(spec.output)
                        dual.holdAction = spec.action(key)
                        dual.tapTimeout = max(1, spec.timeout)
                        return .dualRole(dual)
                    }
                    return .dualRole(DualRoleBehavior(tapAction: action, holdAction: spec.action(key), tapTimeout: spec.timeout))
                }
                if let existing {
                    if existing.action == action, existing.behavior == behavior, existing.isEnabled {
                        changes.append(.unchanged)
                    } else {
                        guard existing.packSource == nil else { throw CLIConflictError(input: spec.input) }
                        rules[index].action = action
                        rules[index].behavior = behavior
                        rules[index].isEnabled = true
                        changes.append(.updated)
                    }
                } else {
                    rules.append(CustomRule(input: spec.input, action: action, behavior: behavior))
                    changes.append(.created)
                }
                let needs = RuleCollectionNeedsExtractor.needs(for: [rules[index].asKeyMapping()])
                guard RuleCollectionNeedsExtractor.unmet(needs).isEmpty else {
                    throw KeyPathError.configuration(.validationFailed(errors: ["The current backend cannot emit the requested action for \(spec.input)."]))
                }
                // Legacy edit-shortcut notes can cause Control to reload as Command.
                let persisted = try await store.rulesInPersistenceFormat([rules[index]])
                guard persisted.first?.action == action else { throw CLIConflictError(input: spec.input) }
                guard seen.insert(binding).inserted || changes.last == .unchanged else {
                    throw KeyPathError.configuration(.validationFailed(errors: ["Conflicting requests for the same input."]))
                }
                // Subtract unrelated conflicts only, even when the requested rule already matches.
                var baseline = rules
                baseline.remove(at: index)
                let conflicts = try await collectionConflicts(adding: rules, baseline: baseline, checkingEnsureInputs: true)
                guard conflicts.isEmpty else {
                    throw CLICollectionConflictError(input: spec.input, conflicts: conflicts, ruleName: rules[index].displayTitle)
                }
            }
            // A collection check cannot decide whole-profile constraints such
            // as space for managed Caps Lock. Parse the complete proposed state
            // using the same session admission as apply, without reloading.
            if !specs.isEmpty {
                let (collections, leader) = try await generationCollections()
                let proposed = try await store.rulesInPersistenceFormat(rules)
                try await ConfigurationService.$callerShowsValidationFailure.withValue(true) {
                    _ = try await service.prepareStandaloneConfiguration(ruleCollections: collections, customRules: proposed, leaderKeyPreference: leader, ensuredInputs: seen)
                }
            }
            guard try await service.snapshotRuleFiles(files) == before else {
                throw RecoverableRuleWrite.Failure.changedFile("rule sources")
            }
            try RecoverableRuleWrite.requireCommittedRules(in: directory)
            var expected = before
            if !dryRun, rules != original {
                expected["customRules"] = try await store.encodedRules(rules)
                try await store.saveRules(rules, expected: .init(files: files, before: before))
            }
            return EnsureResult(changes: changes, revision: .init(files: files, before: expected))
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
        onConflict: CLIConflictStrategy = .fail
    ) async throws -> RuleAddResult {
        try await withMutation {
            let (_, service, files) = try await mutationSources()
            let before = try await service.snapshotRuleFiles(files)
            var rules = try await store.rulesForEdit(snapshot: before["customRules"])
            let baseline = rules.filter { !$0.isForKey(input) }
            let existingIndex = rules.firstIndex(where: { $0.isForKey(input) })

            if let existingIndex {
                switch onConflict {
                case .fail:
                    throw CLIConflictError(input: input)
                case .skip:
                    return .skipped
                case .replace:
                    rules.removeAll { $0.isForKey(input) }
                case .merge:
                    let existing = rules[existingIndex]
                    let merged = try Self.mergeRules(existing: existing, newAction: action, newBehavior: behavior)
                    rules[existingIndex] = merged
                    let conflicts = try await collectionConflicts(adding: rules, baseline: baseline)
                    if !conflicts.isEmpty {
                        throw CLICollectionConflictError(
                            input: input, conflicts: conflicts, ruleName: merged.displayTitle
                        )
                    }
                    if merged.targetLayer == .base {
                        try await service.requireAvailableGlobalInputs([AdmissionEngine.bindingInput(input)])
                    }
                    try await store.saveRules(rules, expected: .init(files: files, before: before))
                    return .merged(CLIRuleDetail(from: merged))
                }
            }

            let layer: RuleCollectionLayer = if let targetLayer {
                Self.parseLayer(targetLayer)
            } else {
                .base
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
            let conflicts = try await collectionConflicts(adding: rules, baseline: baseline)
            if !conflicts.isEmpty {
                if onConflict == .skip {
                    return .skipped
                }
                throw CLICollectionConflictError(
                    input: input, conflicts: conflicts, ruleName: rule.displayTitle
                )
            }

            if rule.targetLayer == .base {
                try await service.requireAvailableGlobalInputs([AdmissionEngine.bindingInput(input)])
            }
            try await store.saveRules(rules, expected: .init(files: files, before: before))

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

    static func parseLayer(_ name: String) -> RuleCollectionLayer {
        switch name.lowercased() {
        case "base": .base
        case "nav", "navigation": .navigation
        default: .custom(name)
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
    public var description: String {
        "Rule already exists for '\(input)'"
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

    private static func canonicalKey(_ key: String) -> String {
        let direct = KanataKeyConverter.convertToKanataKey(key)
        if direct != key || BackendCapabilityProfile.shared.knowsKey(direct) == true { return direct }
        return KanataKeyConverter.convertToKanataKey(CustomRuleValidator.normalizeKey(key))
    }

    private static func valid(_ key: String) -> Bool {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, key.count == 1 || !key.contains(where: { $0 == "(" || $0 == ")" }) else { return false }
        // Inputs reach defsrc as written, without the output alias pass.
        let canonical = KanataKeyConverter.convertToKanataKey(key)
        if let known = BackendCapabilityProfile.shared.knowsKey(canonical) { return known }
        return CustomRuleValidator.validKanataKeys.contains(canonical)
    }

    fileprivate static func validateInput(_ input: String, existing: Bool = true) throws {
        let inputs = KanataKeyConverter.chordKeys(in: input) ?? [input]
        // The parser knows additional aliases that the CLI cannot distinguish
        // from a second physical owner. Use only the CLI's input vocabulary.
        guard Set(inputs.map(KanataKeyConverter.convertToKanataKey)).count == inputs.count, inputs.allSatisfy({ key in
            let token = KanataKeyConverter.convertToKanataKey(key)
            // Symbol names and their literal equivalents can identify the
            // same physical key. Leave edits to these keys to the Rules editor.
            if AutoShiftSymbolsConfig.allSymbolKeys.contains(token) ||
                (token.utf8.count == 1 && token.rangeOfCharacter(from: .alphanumerics) == nil) { return existing }
            // Caps is captured through the managed intermediate key. Other
            // new bindings must be in the session's supported key set.
            if existing, ["nubs", "ro", "kana", "eisu"].contains(token) { return true }
            guard existing || token == "caps" || BackendCapabilityProfile.shared.canEmit(kanataKey: token) else { return false }
            return valid(key) && CustomRuleValidator.validKanataKeys.contains(token)
                && token == Self.canonicalKey(key)
                && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }
        }) else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Invalid input key: \(input)"]))
        }
    }

    fileprivate func validateKeys() throws {
        guard [input, output, hold].compactMap({ $0 }).allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Control characters are not valid key names."]))
        }
        guard hold == nil || timeout <= Int(UInt16.max) else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Tap timeout exceeds 65535 ms."]))
        }
        guard KanataKeyConverter.chordKeys(in: input) == nil else {
            throw KeyPathError.configuration(.validationFailed(errors: ["Use a single input key. Edit chords in Rules."]))
        }
        try Self.validateInput(input, existing: false)
        for key in [output, hold].compactMap({ $0 }) {
            guard !key.contains(where: { $0 == "(" || $0 == ")" }) else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Use a key name for this output."]))
            }
            guard case let .keystroke(rendered) = action(key) else { continue }
            let base = BackendCapabilityProfile.baseKey(of: rendered)
            let modifiers = rendered.dropLast(base.count).split(separator: "-").map { $0 == "AG" ? "RA" : $0 }
            guard Set(modifiers).count == modifiers.count, Self.valid(base),
                  KanataKeyConverter.convertToKanataSequence(rendered) == rendered
            else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Invalid output key: \(key)"]))
            }
        }
    }

    fileprivate static func supports(_ action: KeyAction) -> Bool {
        switch action {
        case let .keystroke(key):
            guard !key.contains(where: { $0 == "(" || $0 == ")" }), key.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
            return valid(BackendCapabilityProfile.baseKey(of: key)) || key == "hyper" || key == "meh"
        case .hyper, .meh: return true
        default: return false
        }
    }

    fileprivate func action(_ value: String) -> KeyAction {
        switch value {
        case "hyper": return .hyper
        case "meh": return .meh
        default:
            // A spaced alias would otherwise become a sequence of words.
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = BackendCapabilityProfile.baseKey(of: trimmed)
            return .keystroke(key: String(trimmed.dropLast(base.count)) + Self.canonicalKey(base))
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
