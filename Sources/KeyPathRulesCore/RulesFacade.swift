import Foundation
import KeyPathCore

public struct RulesFacade: Sendable {
    private let store: CustomRulesStore
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit)?
    /// Loads the rule collections the generated config will be built from.
    ///
    /// Only the CLI-operation path supplies this. A custom rule can collide with a
    /// key an *enabled collection* already claims (its mappings, or its momentary
    /// layer activator), and `ConfigurationService.generateConfiguration` refuses to
    /// generate at all in that case. Without this loader `addRule` only sees other
    /// custom rules, so it happily persists a rule that every later `apply` will
    /// reject — the rule is reported as created, never takes effect, and poisons
    /// the store until it is removed by hand.
    private let collectionLoader: (@Sendable () async throws -> [RuleCollection])?
    /// Reads the saved Leader, which claims its key even when no collection does.
    private let currentLeader: (@Sendable () async -> LeaderKeyPreference)?

    public init() {
        store = .shared
        admission = nil
        collectionLoader = nil
        currentLeader = nil
    }

    package init(
        configDirectory: URL, gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit,
        currentLeader: @escaping @Sendable () async -> LeaderKeyPreference
    ) {
        store = CustomRulesStore(fileURL: configDirectory.appendingPathComponent("CustomRules.json"))
        admission = (gate, permit)
        let collectionStore = RuleCollectionStore(
            fileURL: configDirectory.appendingPathComponent("RuleCollections.json")
        )
        // Refuse an unreadable file rather than check against the defaults.
        collectionLoader = { try await collectionStore.loadCollectionsForEditing() }
        self.currentLeader = currentLeader
    }

    package init(store: CustomRulesStore) {
        self.store = store
        admission = nil
        collectionLoader = nil
        currentLeader = nil
    }

    package init(store: CustomRulesStore, collectionLoader: @escaping @Sendable () async -> [RuleCollection]) {
        self.store = store
        admission = nil
        self.collectionLoader = collectionLoader
        currentLeader = nil
    }

    /// Refuse a rule that would stop the config from generating when saved beside
    /// `others`. Problems already present without it are ignored, so a store that
    /// is already in a bad state does not block an unrelated rule.
    private func requireGeneratable(_ rule: CustomRule, beside others: [CustomRule]) async throws {
        guard let collectionLoader else { return }
        let loaded = try await collectionLoader()
        let current = await currentLeader?()
        let (reconciled, change) = current.map {
            LeaderKeyPreference.reconciledForGeneration(loaded, current: $0)
        } ?? (loaded, nil)
        // Apply uses the reconciled collections, but does not save them. The app's
        // next save uses the file, so the rule must fit both.
        let keymaps = await AppKeymapStore(
            fileURL: store.persistenceURL.deletingLastPathComponent().appendingPathComponent("AppKeymaps.json")
        )
        // An unreadable app keymaps file stops generation by itself. It must not
        // hide a problem with this rule, so check what can be checked.
        let appKeys = await ConfigurationService.appSpecificKeys(in: (try? keymaps.loadForMutation()) ?? [])
        for collections in [reconciled, loaded] {
            try Self.requireGeneratable(
                rule, beside: others, collections: collections, leader: change ?? current, appSpecificKeys: appKeys
            )
        }
    }

    private static func requireGeneratable(
        _ rule: CustomRule, beside others: [CustomRule], collections: [RuleCollection],
        leader: LeaderKeyPreference?, appSpecificKeys: AppSpecificKeys
    ) throws {
        func conflicts(_ rules: [CustomRule]) -> [KeyPathError.MappingConflictInfo] {
            // Custom rules first, exactly as generateConfiguration orders them.
            AdmissionEngine.mappingConflicts(
                in: ConfigurationService.globalCollections(rules.asRuleCollections() + collections), leaderKey: leader
            )
        }
        let before = Set(conflicts(others).map(\.description))
        let added = conflicts(others + [rule]).filter { !before.contains($0.description) }
        guard added.isEmpty else {
            throw CLICollectionConflictError(input: rule.input, conflicts: added, ruleName: rule.displayTitle)
        }
        guard let leader else { return }
        // The menu is filled only while its app runs. The rule must work either way.
        for menu in [nil, WindowManagerMenu.anyApp] {
            try requireSequences(
                with: rule, beside: others, collections: WindowManagerMenu.filling(collections, with: menu),
                leader: leader, appSpecificKeys: appSpecificKeys
            )
        }
    }

    private static func requireSequences(
        with rule: CustomRule, beside others: [CustomRule], collections: [RuleCollection],
        leader: LeaderKeyPreference, appSpecificKeys: AppSpecificKeys
    ) throws {
        func sequenceFailure(_ rules: [CustomRule]) -> (any Error)? {
            do {
                try KanataConfiguration.validateSequences(
                    ConfigurationService.globalCollections(rules.asRuleCollections() + collections),
                    leader: leader, appSpecificKeys: appSpecificKeys
                )
                return nil
            } catch { return error }
        }
        /// When sequences already failed, the rule is still refused if it adds to that:
        /// with a chord on the Leader, or by filling a layer that a sequence uses.
        func addsToFailure() -> Bool {
            let filled = KanataConfiguration.sequenceLayers(in: [rule].asRuleCollections())
                .subtracting(KanataConfiguration.sequenceLayers(in: others.asRuleCollections() + collections))
            return KanataConfiguration.hasChord(using: leader, in: [rule].asRuleCollections())
                || KanataConfiguration.hasSequence(using: filled, in: collections)
        }
        if let failure = sequenceFailure(others + [rule]), sequenceFailure(others) == nil || addsToFailure() {
            throw CLIUnusableRuleError(input: rule.input, reason: failure.localizedDescription)
        }
    }

    /// Leaves out the rule by position, because a saved file can repeat an ID.
    private func requireGeneratable(at index: Int, in rules: [CustomRule]) async throws {
        var others = rules
        let rule = others.remove(at: index)
        try await requireGeneratable(rule, beside: others)
    }

    /// Make each rule from `remapRule` the one its key uses, then save them all at once.
    /// If one row is refused, nothing is saved. A rule that already does this stays as
    /// it is and is only turned on. Each row is checked beside the rows before it.
    package func ensureRules(_ wanted: [CustomRule], dryRun: Bool = false) async throws -> [RuleEnsureOutcome] {
        try await edit(dryRun: dryRun) { rules in
            var outcomes: [RuleEnsureOutcome] = []
            for rule in wanted {
                let book = RuleBook(rules)
                if let index = book.index(of: rule.input), Self.isAlreadySaved(rule, as: CLIRuleDetail(from: rules[index])) {
                    outcomes.append(rules[index].isEnabled ? .unchanged : .updated)
                    rules[index].isEnabled = true
                    try await requireGeneratable(at: index, in: rules)
                    continue
                }
                // A new row replaces only the rule on its own layer.
                let others = book.removing(rule.input, on: rule.targetLayer)
                outcomes.append(others.count == rules.count ? .created : .updated)
                try await requireGeneratable(rule, beside: others)
                rules = others + [rule]
            }
            return outcomes
        }
    }

    /// Whether `existing`, once turned on, does what `rule`, made by `remapRule`, asks for.
    private static func isAlreadySaved(_ rule: CustomRule, as existing: CLIRuleDetail) -> Bool {
        guard existing.action.outputString == rule.action.outputString else { return false }
        guard case let .dualRole(wanted) = rule.behavior else { return existing.behavior == nil }
        guard case let .dualRole(current) = existing.behavior else { return false }
        // Generation uses the behavior's own tap action, which can differ from the rule's.
        return current.tapActionString == wanted.tapActionString
            && current.holdActionString == wanted.holdActionString && current.tapTimeout == wanted.tapTimeout
    }

    /// A checked change to the custom rules. Only `edit` below can make one, and
    /// the store's `commit` accepts nothing else, so commands cannot save another way.
    struct CheckedEdit: Sendable {
        let rules: [CustomRule]
        /// The file the change was checked against, or nil if there was none.
        let original: Data?

        fileprivate init(rules: [CustomRule], original: Data?) {
            self.rules = rules
            self.original = original
        }
    }

    /// Every command that changes custom rules goes through here: one permit, one
    /// read, one save. If `plan` throws, nothing is saved.
    private func edit<Result: Sendable>(
        dryRun: Bool = false, _ plan: @Sendable (inout [CustomRule]) async throws -> Result
    ) async throws -> Result {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            try RecoverableRuleWrite.requireNothingInterrupted(in: directory)
            let (saved, original) = try await store.snapshotForEditing()
            var rules = saved
            let result = try await plan(&rules)
            if !dryRun, rules != saved {
                try await store.commit(CheckedEdit(rules: rules, original: original))
            }
            return result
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

    /// The rule that `rule ensure` asks for.
    package static func remapRule(input: String, output: String, hold: String? = nil, timeout: Int = 200) -> CustomRule {
        /// A name that means a key is saved as that key, as `rule add` does.
        func key(_ name: String) -> KeyAction {
            .keystroke(key: CustomRuleValidator.isValidKey(name) ? CustomRuleValidator.normalizeKey(name) : name)
        }
        return CustomRule(
            input: input,
            action: key(output),
            behavior: hold.map { .dualRole(DualRoleBehavior(
                tapAction: key(output),
                holdAction: key($0),
                tapTimeout: timeout
            )) }
        )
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
        try await edit(dryRun: dryRun) { rules in
            let layer: RuleCollectionLayer = if let targetLayer {
                try Self.parseLayer(LayerEdit.checkedName(targetLayer))
            } else {
                .base
            }
            let existingIndex = RuleBook(rules).index(of: input, layer: layer)

            if let existingIndex {
                switch onConflict {
                case .fail:
                    throw CLIConflictError(input: input)
                case .skip:
                    return .skipped
                case .replace:
                    rules = RuleBook(rules).removing(input, on: layer)
                case .merge:
                    let existing = rules[existingIndex]
                    let merged = try Self.mergeRules(existing: existing, newAction: action, newBehavior: behavior)
                    rules[existingIndex] = merged
                    try await requireGeneratable(at: existingIndex, in: rules)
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

            // A key an enabled collection already claims cannot be taken by a custom
            // rule: config generation refuses the whole file rather than silently
            // picking a winner. Refuse here, before anything is written, so the CLI
            // never reports a rule as created that can never be applied.
            do {
                try await requireGeneratable(rule, beside: rules)
            } catch let error where onConflict == .skip
                && (error is CLICollectionConflictError || error is CLIUnusableRuleError)
            {
                return .skipped
            }

            rules.append(rule)
            let detail = CLIRuleDetail(from: rule)
            return existingIndex != nil ? .replaced(detail) : .created(detail)
        }
    }

    public func listRules(enabledOnly: Bool = false) async -> [CLIRuleDetail] {
        await store.listRules(enabledOnly: enabledOnly)
    }

    // Without a layer, these four pick the same rule: see `RuleBook.index`.

    public func showRule(input: String, layer: String? = nil) async -> CLIRuleDetail? {
        await store.showRule(input: input, layer: layer)
    }

    /// Removes the rule that `showRule` returns, and any other rule for the key on that layer.
    public func removeRemap(input: String, layer: String? = nil) async throws -> RuleChange? {
        try await edit { rules in
            let book = RuleBook(rules)
            guard let shown = book.rule(for: input, layer: layer.map(Self.parseLayer)) else { return nil }
            rules = book.removing(input, on: shown.targetLayer)
            return RuleChange(shown)
        }
    }

    public func enableRule(input: String, layer: String? = nil) async throws -> RuleChange? {
        try await edit { rules in
            guard let index = RuleBook(rules).index(of: input, layer: layer.map(Self.parseLayer)) else {
                return nil
            }
            rules[index].isEnabled = true
            try await requireGeneratable(at: index, in: rules)
            return RuleChange(rules[index])
        }
    }

    public func disableRule(input: String, layer: String? = nil) async throws -> RuleChange? {
        try await edit { rules in
            guard let index = RuleBook(rules).index(of: input, layer: layer.map(Self.parseLayer)) else {
                return nil
            }
            rules[index].isEnabled = false
            return RuleChange(rules[index])
        }
    }

    /// The layers where the key has a rule, for saying where else to look.
    package func layers(withRuleFor input: String) async -> [String] {
        await store.layers(withRuleFor: input)
    }

    static func parseLayer(_ name: String) -> RuleCollectionLayer {
        switch name.lowercased() {
        case "base": .base
        case "nav", "navigation": .navigation
        // As saved, so that checks compare the same name generation will see.
        default: .custom(name.lowercased())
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

/// The rule a command changed. A key can have one on each layer, so commands say which.
public struct RuleChange: Sendable, Equatable {
    public let title: String
    public let layer: String

    init(_ rule: CustomRule) {
        title = rule.displayTitle
        layer = rule.targetLayer.kanataName
    }
}

package enum RuleEnsureOutcome: String, Sendable {
    case unchanged, created, updated
}

/// Another program saved the rules while a command was checking its change.
public struct RulesChangedDuringEditError: LocalizedError, CustomStringConvertible {
    package init() {}

    public var description: String {
        "Your rules changed while this command was running. Nothing was saved. Run it again."
    }

    public var errorDescription: String? {
        description
    }
}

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

/// Config generation refuses the rule for a reason other than two owners for one
/// key, such as a chord that uses the Leader while Sequences is on.
public struct CLIUnusableRuleError: Error, CustomStringConvertible {
    public let input: String
    public let reason: String
    public var description: String {
        "Rule for '\(input)' cannot be used. \(reason)"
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
