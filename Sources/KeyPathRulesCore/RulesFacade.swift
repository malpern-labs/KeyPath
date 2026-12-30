import Foundation
import KeyPathCore

public struct RulesFacade: Sendable {
    private let store: CustomRulesStore
    private var service: ConfigurationService?
    private var commandValidation: (@Sendable ([CustomRule]) async throws -> Void)?
    private var preferences: RecoverableRuleWrite.PreferenceDefaults?
    private var leaderOverride: LeaderKeyPreference?
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit?)?
    /// A scoped command loads competing packs.
    /// An isolated store can supply its own collections or work without them.
    private let collectionLoader: (@Sendable () async throws -> [RuleCollection])?

    package init(
        configDirectory: URL, gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit,
        service: ConfigurationService, preferences: RecoverableRuleWrite.PreferenceDefaults,
        validate: @escaping @Sendable ([CustomRule]) async throws -> Void
    ) {
        commandValidation = validate
        self.service = service
        self.preferences = preferences
        store = CustomRulesStore(fileURL: configDirectory.appendingPathComponent("CustomRules.json"))
        admission = (gate, permit)
        let collectionStore = RuleCollectionStore(
            fileURL: configDirectory.appendingPathComponent("RuleCollections.json")
        )
        collectionLoader = { try await collectionStore.loadCollectionsForEditing() }
    }

    init(store: CustomRulesStore, gate: ConfigurationOperationGate? = nil) {
        self.store = store
        admission = gate.map { ($0, nil) }
        collectionLoader = nil
    }

    init(
        store: CustomRulesStore, collectionLoader: @escaping @Sendable () async throws -> [RuleCollection],
        leader: LeaderKeyPreference = .default, gate: ConfigurationOperationGate? = nil
    ) {
        leaderOverride = leader
        self.store = store
        admission = gate.map { ($0, nil) }
        self.collectionLoader = collectionLoader
    }

    private func owners(in directory: URL) async throws -> RuleBook.Owners {
        let apps = try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).loadForMutation()
        let collections = try await collectionLoader?() ?? []
        let leader = leaderOverride ?? preferences.map {
            LeaderKeyPreference(persistedData: $0.value.data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key))
        } ?? .default
        return RuleBook.Owners(collections: collections, currentLeader: leader, apps: apps)
    }

    /// Only the edit operation can pair these bytes with the checked source revision.
    struct CheckedEdit: Sendable {
        let replacement: Data?
        let original: Data?
        let sources: RuleBook.Revision
        let legacyFingerprint: Data?

        fileprivate init(replacement: Data?, original: Data?, sources: RuleBook.Revision, legacyFingerprint: Data?) {
            self.replacement = replacement
            self.original = original
            self.sources = sources
            self.legacyFingerprint = legacyFingerprint
        }
    }

    /// One permit, one candidate and one commit for every custom-rule command.
    /// Disabling or removing a broken assignment must still be possible.
    private func edit<Result: Sendable>(
        admitting: Bool = true, dryRun: Bool = false, repairOnly: Bool = false,
        additionalValidation: (@Sendable ([CustomRule]) async throws -> Void)? = nil,
        _ plan: @Sendable (inout RuleBook.Edit) throws -> Result
    ) async throws -> Result {
        // Scoped commands validate by default, including remove and disable.
        // An explicit offline repair can remove broken entries one at a time
        // without generating or applying a still-invalid configuration.
        let requiredValidation = repairOnly ? nil : commandValidation
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            try Self.requireCommittedRules(in: directory)
            let sources = try RuleBook.Revision(directory: directory, preferences: preferences)
            let (original, revision) = try await store.mutationSnapshot()
            let context = admitting ? try await owners(in: directory) : nil
            var edit = try RuleBook.Edit(original, owners: context)
            let result = try plan(&edit)
            do {
                let rules = edit.rules
                let changed = original != rules
                let bytes: Data
                if admitting || requiredValidation != nil {
                    let checked = try await store.checkedEncoding(rules)
                    bytes = checked.bytes
                    let persisted = checked.rules
                    // Callers can reject more candidates, never relax the operation's policy.
                    try await requiredValidation?(persisted)
                    try await additionalValidation?(persisted)
                } else { bytes = try await store.encodedRules(rules) }
                // Offline repair can remove a broken rule even when generation
                // fails. If the old configuration is reproducible, retain proof
                // before changing the only source that could reproduce it.
                var legacy: Data?
                if requiredValidation != nil {
                    legacy = await service?.verifiedLegacyFingerprint
                } else if repairOnly, changed, let commandValidation {
                    await service?.clearLegacyProof()
                    do {
                        try await commandValidation(original)
                    } catch let invalid as EnsureValidationError {
                        throw invalid
                    } catch {
                        try Task.checkCancellation()
                    }
                    // Verification precedes engine validation. A missing include
                    // does not invalidate an already verified source fingerprint.
                    legacy = await service?.verifiedLegacyFingerprint
                }
                let candidate = CheckedEdit(replacement: changed && !dryRun ? bytes : nil, original: revision,
                                            sources: sources, legacyFingerprint: legacy)
                let committed = try await store.commit(candidate)
                if !dryRun { await service?.didCommitCLIRules(committed) }
            } catch let recovery as RuleSaveRecoveryError {
                throw recovery
            } catch {
                throw EnsureValidationError(message: error.localizedDescription)
            }
            return result
        }
    }

    package static func requireCommittedRules(in directory: URL) throws {
        try requireNoDeviceRecovery(in: directory)
        try requireNoJournal(in: directory, scopes: [.rules, .appKeymaps, .packRules, .rawConfig])
    }

    /// A CLI reload cannot change the set of grabbed devices. Leave the
    /// journal for the app, which owns both recovery and the required restart.
    package static func requireNoDeviceRecovery(in directory: URL) throws {
        try requireNoJournal(in: directory, scopes: [.deviceRules])
    }

    private static func requireNoJournal(in directory: URL, scopes: [RecoverableRuleWrite.Scope]) throws {
        for scope in scopes {
            let journal = RecoverableRuleWrite.journalURL(directory, scope: scope)
            var metadata = stat()
            // Treat unreadable paths and dangling symlinks as pending too.
            if lstat(journal.path, &metadata) == 0 || errno != ENOENT {
                throw NSError(domain: "KeyPath.ConfigFacade", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: scope == .deviceRules ? "Device recovery requires a restart. Restart KeyPath before retrying." : "Configuration recovery is pending. Run 'keypath-cli config apply' before retrying."
                ])
            }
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
        let results = try await ensureRemaps([EnsureSpec(input: input, output: output)])
        return results.first != .created
    }

    @discardableResult
    public func addTapHoldRemap(input: String, tap: String, hold: String, timeout: Int = 200) async throws -> Bool {
        let results = try await ensureRemaps([EnsureSpec(input: input, output: tap, hold: hold, timeout: timeout)])
        return results.first != .created
    }

    /// Stage the entire request under one operation permit. A rejected entry must
    /// leave earlier entries unwritten, including when a key has multiple aliases.
    package func ensureRemaps(
        _ specs: [EnsureSpec], dryRun: Bool = false,
        validateCandidate: (@Sendable ([CustomRule]) async throws -> Void)? = nil
    ) async throws -> [EnsureChange] {
        try await edit(dryRun: dryRun, additionalValidation: validateCandidate) { edit in
            var staged: [(Int, EnsureChange)] = []
            for spec in specs {
                try spec.validate()
                let entry = try edit.resolve(spec.input, layer: .base)
                let index = entry?.index ?? edit.rules.count
                let rule: CustomRule
                if let entry {
                    // A batch can return to its original action. Always take
                    // timing and device preferences from that original record.
                    let source = edit.original.indices.contains(index) ? edit.original[index] : entry.rule
                    rule = spec.updating(source)
                } else {
                    rule = spec.rule
                }
                try edit.assign(rule, replacing: entry?.index)
                let change: EnsureChange = entry.map { edit.rules[index] == $0.rule ? .unchanged : .updated } ?? .created
                staged.append((index, change))
            }
            return staged.map { index, change in
                edit.original.indices.contains(index) && edit.rules[index] == edit.original[index] ? .unchanged : change
            }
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
        dryRun: Bool = false,
        validateCandidate: (@Sendable ([CustomRule]) async throws -> Void)? = nil
    ) async throws -> RuleAddResult {
        try await edit(dryRun: dryRun, additionalValidation: validateCandidate) { edit in
            let layer = targetLayer.map(Self.parseLayer) ?? .base
            let existing = try edit.resolve(input, layer: layer)
            if let existing {
                switch onConflict {
                case .fail: throw CLIConflictError(input: input)
                case .skip: return .skipped
                case .replace: break
                case .merge:
                    var merged = try Self.mergeRules(existing: existing.rule, newAction: action, newBehavior: behavior)
                    if let shiftedOutput { merged.shiftedOutput = shiftedOutput }
                    if let title { merged.title = title }
                    if let notes { merged.notes = notes }
                    if let deviceOverrides { merged.deviceOverrides = deviceOverrides }
                    try edit.assign(merged, replacing: existing.index, includingDisabled: true)
                    return .merged(CLIRuleDetail(from: edit.rules[existing.index]))
                }
            }
            let rule = CustomRule(
                id: existing?.rule.id ?? UUID(), title: title ?? "", input: input, action: action,
                shiftedOutput: shiftedOutput, notes: notes, createdAt: existing?.rule.createdAt ?? Date(),
                behavior: behavior, targetLayer: layer, deviceOverrides: deviceOverrides
            )
            do {
                try edit.assign(rule, replacing: existing?.index)
            } catch is CLICollectionConflictError where onConflict == .skip {
                return .skipped
            }
            let detail = CLIRuleDetail(from: edit.rules[existing?.index ?? (edit.rules.count - 1)])
            return existing != nil ? .replaced(detail) : .created(detail)
        }
    }

    public func listRules(enabledOnly: Bool = false) async -> [CLIRuleDetail] {
        await store.listRules(enabledOnly: enabledOnly)
    }

    public func showRule(input: String) async -> CLIRuleDetail? {
        await store.showRule(input: input)
    }

    public func removeRemap(input: String) async throws -> Bool {
        try await removal(input: input, dryRun: false) != nil
    }

    package func previewRemoval(input: String) async throws -> CLIRuleDetail? {
        try await removal(input: input, dryRun: true)
    }

    package func removal(input: String, dryRun: Bool, repairOnly: Bool = false) async throws -> CLIRuleDetail? {
        try await edit(admitting: false, dryRun: dryRun, repairOnly: repairOnly) { edit in
            guard let entry = try edit.resolve(input, repairing: repairOnly) else { return nil }
            edit.remove(at: entry.index)
            return CLIRuleDetail(from: entry.rule)
        }
    }

    public func enableRule(input: String) async throws -> String? {
        try await edit { edit in
            guard let entry = try edit.resolve(input) else { return nil }
            var rule = entry.rule
            rule.isEnabled = true
            try edit.assign(rule, replacing: entry.index)
            return rule.displayTitle
        }
    }

    public func disableRule(input: String, repairOnly: Bool = false) async throws -> String? {
        try await edit(admitting: false, repairOnly: repairOnly) { edit in
            guard let entry = try edit.resolve(input, repairing: repairOnly) else { return nil }
            var rule = entry.rule
            rule.isEnabled = false
            try edit.assign(rule, replacing: entry.index)
            return rule.displayTitle
        }
    }

    static func parseLayer(_ name: String) -> RuleCollectionLayer {
        switch name.lowercased() {
        case "base": .base
        case "nav", "navigation": .navigation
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

package protocol RuleEditFailure: LocalizedError {}

package struct RuleSaveRecoveryError: RuleEditFailure {
    let message: String
    package var errorDescription: String? {
        message
    }
}

package struct EnsureValidationError: RuleEditFailure {
    let message: String
    package var errorDescription: String? {
        message
    }
}

package enum EnsureChange: Sendable {
    case created, updated, unchanged
}

package struct EnsureSpec: Codable, Sendable {
    package let input: String
    package let output: String
    let hold: String?
    let timeout: Int

    package init(input: String, output: String, hold: String? = nil, timeout: Int = 200) {
        self.input = input
        self.output = output
        self.hold = hold
        self.timeout = max(1, timeout)
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            input: values.decode(String.self, forKey: .input),
            output: values.decode(String.self, forKey: .output),
            hold: values.decodeIfPresent(String.self, forKey: .hold),
            timeout: values.decodeIfPresent(Int.self, forKey: .timeout) ?? 200
        )
    }

    fileprivate func validate() throws {
        try RuleBook.validateInput(input)
        let chord = KanataKeyConverter.chordKeys(in: input)
        guard ["hyper", "meh"].contains(output.lowercased()) || RuleBook.outputKey(output) != nil else { throw EnsureValidationError(message: "Invalid output key.") }
        if let hold {
            guard timeout <= Int(UInt16.max) else { throw EnsureValidationError(message: "Tap timeout cannot exceed 65535 ms.") }
            guard chord == nil else {
                throw EnsureValidationError(message: "A chord cannot have a separate hold action. Choose one input key or omit --hold.")
            }
            guard ["hyper", "meh"].contains(hold.lowercased()) || RuleBook.outputKey(hold) != nil else { throw EnsureValidationError(message: "Invalid hold key.") }
        }
    }

    private func action(_ key: String) -> KeyAction {
        switch key.lowercased() {
        case "hyper": return .hyper
        case "meh": return .meh
        default: break
        }
        return .keystroke(key: KanataKeyConverter.convertToKanataKey(key))
    }

    fileprivate var rule: CustomRule {
        let tap = action(output)
        let behavior = hold.map {
            MappingBehavior.dualRole(DualRoleBehavior(tapAction: tap, holdAction: action($0), tapTimeout: timeout))
        }
        return CustomRule(input: input, action: tap, behavior: behavior)
    }

    fileprivate func updating(_ existing: CustomRule) -> CustomRule {
        var updated = RuleBook.remap(input: input, action: action(output), layer: .base, existing: existing)
        if let hold, case var .dualRole(dual) = existing.behavior {
            dual.tapAction = updated.action
            dual.holdAction = action(hold)
            dual.tapTimeout = timeout
            if !dual.useReleaseOrder, dual.useOppositeHand || dual.useOppositeHandRelease {
                dual.holdTimeout = timeout
            }
            updated.behavior = .dualRole(dual)
        } else {
            updated.behavior = rule.behavior
        }
        return updated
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
        let owners = conflicts.flatMap(\.conflictingCollections)
        let names = owners.filter { $0 != ruleName && seen.insert($0).inserted }
        // A pack can have the same display title as the proposed rule.
        return names.isEmpty ? Array(owners.prefix(1)) : names
    }

    public var explanation: String {
        conflicts.map(\.userExplanation).joined(separator: "\n\n")
    }

    public var description: String {
        "Key '\(input)' is already used by \(collectionNames.joined(separator: ", "))"
    }
}
