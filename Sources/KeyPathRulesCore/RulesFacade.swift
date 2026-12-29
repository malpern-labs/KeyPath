import Foundation
import KeyPathCore

public struct RulesFacade: Sendable {
    private let store: CustomRulesStore
    private var leaderOverride: LeaderKeyPreference?
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit?)?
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

    public init() {
        store = .shared
        admission = nil
        collectionLoader = nil
    }

    package init(
        configDirectory: URL, gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit,
        leader: LeaderKeyPreference? = nil
    ) {
        leaderOverride = leader
        store = CustomRulesStore(fileURL: configDirectory.appendingPathComponent("CustomRules.json"))
        admission = (gate, permit)
        let collectionStore = RuleCollectionStore(
            fileURL: configDirectory.appendingPathComponent("RuleCollections.json")
        )
        collectionLoader = { try await collectionStore.loadCollectionsForEditing() }
    }

    package init(store: CustomRulesStore, gate: ConfigurationOperationGate? = nil) {
        self.store = store
        admission = gate.map { ($0, nil) }
        collectionLoader = nil
    }

    package init(
        store: CustomRulesStore, collectionLoader: @escaping @Sendable () async throws -> [RuleCollection],
        leader: LeaderKeyPreference = .default, gate: ConfigurationOperationGate? = nil
    ) {
        leaderOverride = leader
        self.store = store
        admission = gate.map { ($0, nil) }
        self.collectionLoader = collectionLoader
    }

    /// Use the same leader selection as ConfigFacade.applyConfiguration. A preference
    /// can reserve a key even when there is no corresponding pack on disk.
    private struct Claims {
        let collections: [RuleCollection]
        let leader: LeaderKeyPreference
        let appKeys: Set<String>

        func introduced(by rules: [CustomRule], over baseline: [CustomRule]) -> [KeyPathError.MappingConflictInfo] {
            let after = conflicts(in: rules)
            guard !after.isEmpty else { return [] }
            let before = Set(conflicts(in: baseline).map(\.description))
            return after.filter { !before.contains($0.description) }
        }

        private func conflicts(in rules: [CustomRule]) -> [KeyPathError.MappingConflictInfo] {
            let all = rules.asRuleCollections() + collections
            var result = AdmissionEngine.mappingConflicts(in: all, leaderKey: leader, checkChordGroupOverlaps: true)
            // App switches fall back to the physical key, hiding any base rule.
            for rule in rules where rule.isEnabled && rule.targetLayer == .base &&
                appKeys.contains(KanataKeyConverter.convertToKanataKey(rule.input))
            {
                result.append(.init(inputKey: rule.input, layer: rule.targetLayer.kanataName,
                                    conflictingCollections: [rule.displayTitle, String(localized: "App-Specific Rules")]))
            }
            // Generation also checks sequence interception. The ordinary slot
            // check treats a chord as a group, so it cannot see its Leader member.
            guard SequencesConfig.active(in: all, leader: leader) != nil else { return result }
            let key = KanataKeyConverter.convertToKanataKey(leader.key)
            for owner in all where owner.isEnabled {
                for mapping in KanataConfiguration.effectiveMappings(for: owner) {
                    guard let keys = KanataKeyConverter.chordKeys(in: mapping.input),
                          keys.map(KanataKeyConverter.convertToKanataKey).contains(key) else { continue }
                    result.append(.init(
                        inputKey: mapping.input, layer: owner.targetLayer.kanataName,
                        conflictingCollections: [owner.name, String(localized: "Leader Key")]
                    ))
                }
            }
            return result
        }
    }

    /// Other programs can edit source files without the configuration permit.
    private func admissionFiles() async throws -> [String: Data] {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        var files: [String: Data] = [:]
        for name in ["RuleCollections.json", "AppKeymaps.json", "keypath.kbd", "keypath-apps.kbd"] {
            do { files[name] = try Data(contentsOf: directory.appendingPathComponent(name)) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { continue }
        }
        return files
    }

    private func recheckAdmission(_ before: [String: Data]) async throws {
        guard try await admissionFiles() == before else {
            throw EnsureValidationError(message: "Configuration changed during validation. Retry with the current rules.")
        }
    }

    private func claims() async throws -> Claims {
        let appsURL = await store.persistenceURL.deletingLastPathComponent().appendingPathComponent("AppKeymaps.json")
        let apps = try await AppKeymapStore(fileURL: appsURL).loadForMutation()
        let appKeys = Set(apps.filter(\.mapping.isEnabled).flatMap { $0.overrides.map { KanataKeyConverter.convertToKanataKey($0.inputKey) } })
        guard let collectionLoader else { return Claims(collections: [], leader: .default, appKeys: appKeys) }
        var collections = try await collectionLoader()
        var leader = leaderOverride ?? LeaderKeyPreference(persistedData: RecoverableRuleWrite.PreferenceDefaults.canonical
            .data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key))
        if let selected = LeaderKeyPreference.reconciled(from: collections, current: leader) {
            leader = selected
            collections = LeaderKeyPreference.reconcileLeaderActivators(
                in: collections, key: selected.key, targetLayer: selected.targetLayer
            )
        }
        // As in configuration generation, these are reference mappings only.
        return Claims(collections: collections.filter { $0.id != RuleCollectionIdentifier.neovimTerminal }, leader: leader, appKeys: appKeys)
    }

    private func withMutation<Result: Sendable>(
        _ body: @Sendable () async throws -> Result
    ) async throws -> Result {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            // Reading a staged revision can falsely report "unchanged", or a write
            // can prevent rollback. Only config apply should perform recovery here.
            try Self.requireCommittedRules(in: directory)
            return try await body()
        }
    }

    package static func requireCommittedRules(in directory: URL) throws {
        let scopes: [RecoverableRuleWrite.Scope] = [.rules, .appKeymaps, .packRules, .rawConfig, .deviceRules]
        for scope in scopes {
            let journal = RecoverableRuleWrite.journalURL(directory, scope: scope)
            var metadata = stat()
            // Treat unreadable paths and dangling symlinks as pending too.
            if lstat(journal.path, &metadata) == 0 || errno != ENOENT {
                throw NSError(domain: "KeyPath.ConfigFacade", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Configuration recovery is pending. Run 'keypath-cli config apply' before retrying."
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
        try await withMutation {
            let (original, revision) = try await store.mutationSnapshot()
            guard Set(original.map(\.id)).count == original.count else {
                throw EnsureValidationError(message: "Duplicate rule IDs. Repair CustomRules.json before editing.")
            }
            var rules = original
            let inputs = try await admissionFiles()
            let claims = try await claims()
            var staged: [(Int, EnsureChange)] = []
            for spec in specs {
                try spec.validate()
                // Ensure addresses only the base layer. Compare against the other
                // owners so even a matching but previously invalid rule is checked.
                // Pack bindings also live in CustomRules.json. Keep them among
                // the owners checked for conflicts, never among the edits.
                let existing = Self.editableIndex(for: spec.input, layer: .base, in: rules)
                var others = rules
                if let existing { others.remove(at: existing) }
                let change: EnsureChange
                let rule: CustomRule
                if let existing {
                    let current = rules[existing]
                    // A repeated batch may change a slot and then return to its
                    // original assignment. Retain the original behavior options.
                    let source = original.indices.contains(existing) ? original[existing] : current
                    try Self.checkChord(source)
                    if source.shiftedOutput?.isEmpty == false, spec.hold != nil || ["hyper", "meh"].contains(spec.output.lowercased()) {
                        throw EnsureValidationError(message: "Remove the Shift override on \(spec.input) before assigning a hold action, Hyper or Meh.")
                    }
                    rule = spec.updating(source)
                    change = rule == current ? .unchanged : .updated
                    rules[existing] = rule
                } else {
                    rule = spec.rule
                    change = .created
                    rules.append(rule)
                }
                let conflicts = claims.introduced(by: rules, over: others)
                if !conflicts.isEmpty {
                    throw CLICollectionConflictError(input: spec.input, conflicts: conflicts, ruleName: rule.displayTitle)
                }
                staged.append((existing ?? (rules.count - 1), change))
            }
            if !specs.isEmpty {
                do {
                    let persisted = try await store.rulesInPersistenceFormat(rules)
                    guard try await store.encodedRules(persisted) == store.encodedRules(rules) else {
                        throw EnsureValidationError(message: "The mapping would change on reload. Check existing shortcut notes.")
                    }
                    try await validateCandidate?(persisted)
                } catch {
                    throw EnsureValidationError(message: error.localizedDescription)
                }
            }
            // Report each staged step only for slots with a net change.
            let changes = staged.map { index, change in
                original.indices.contains(index) && rules[index] == original[index] ? EnsureChange.unchanged : change
            }
            try await recheckAdmission(inputs)
            if dryRun || rules == original {
                try await store.requireRevision(revision)
            } else {
                try await store.saveRules(rules, replacing: revision)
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
        onConflict: CLIConflictStrategy = .fail
    ) async throws -> RuleAddResult {
        try await withMutation {
            let (snapshot, revision) = try await store.mutationSnapshot()
            var rules = snapshot
            let layer = targetLayer.map(Self.parseLayer) ?? .base
            let existingIndex = Self.editableIndex(for: input, layer: layer, in: rules)
            var baseline = rules
            if let existingIndex { baseline.remove(at: existingIndex) }

            if let existingIndex {
                switch onConflict {
                case .fail:
                    throw CLIConflictError(input: input)
                case .skip:
                    return .skipped
                case .replace:
                    rules = baseline
                case .merge:
                    let existing = rules[existingIndex]
                    let merged = try Self.mergeRules(existing: existing, newAction: action, newBehavior: behavior)
                    rules[existingIndex] = merged
                    let conflicts = try await claims().introduced(by: rules, over: baseline)
                    if !conflicts.isEmpty {
                        throw CLICollectionConflictError(
                            input: input, conflicts: conflicts, ruleName: merged.displayTitle
                        )
                    }
                    try await store.saveRules(rules, replacing: revision)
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
            let conflicts = try await claims().introduced(by: rules, over: baseline)
            if !conflicts.isEmpty {
                if onConflict == .skip {
                    return .skipped
                }
                throw CLICollectionConflictError(
                    input: input, conflicts: conflicts, ruleName: rule.displayTitle
                )
            }

            try await store.saveRules(rules, replacing: revision)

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

    private static func checkChord(_ rule: CustomRule) throws {
        guard KanataKeyConverter.chordKeys(in: rule.input) != nil else { return }
        if rule.behavior != nil || rule.shiftedOutput?.isEmpty == false || rule.deviceOverrides?.isEmpty == false {
            throw EnsureValidationError(message: "Chords support one action without hold, Shift or device overrides.")
        }
    }

    private static func editableIndex(for input: String, layer: RuleCollectionLayer, in rules: [CustomRule]) -> Int? {
        let editable = rules.indices.filter { rules[$0].packSource == nil && rules[$0].targetLayer.kanataName == layer.kanataName }
        return editable.first { rules[$0].input == input } ?? editable.first { rules[$0].isForKey(input) }
    }

    /// Commands without a layer argument address the base assignment first.
    /// Keep the previous lookup for a key mapped only on another layer.
    static func commandIndex(for input: String, in rules: [CustomRule]) -> Int? {
        editableIndex(for: input, layer: .base, in: rules)
            ?? rules.firstIndex { $0.targetLayer == .base && $0.isForKey(input) }
            ?? rules.firstIndex { $0.isForKey(input) }
    }

    public func removeRemap(input: String) async throws -> Bool {
        try await withMutation {
            let (snapshot, revision) = try await store.mutationSnapshot()
            var rules = snapshot
            guard let index = Self.commandIndex(for: input, in: rules) else { return false }
            rules.remove(at: index)
            try await store.saveRules(rules, replacing: revision)
            return true
        }
    }

    public func enableRule(input: String) async throws -> String? {
        try await enableRule(input: input, validateCandidate: nil)
    }

    package func enableRule(input: String, validateCandidate: (@Sendable ([CustomRule]) async throws -> Void)?) async throws -> String? {
        try await withMutation {
            let (snapshot, revision) = try await store.mutationSnapshot()
            var rules = snapshot
            guard let index = Self.commandIndex(for: input, in: rules) else {
                return nil
            }
            var baseline = rules
            baseline.remove(at: index)
            try Self.checkChord(rules[index])
            rules[index].isEnabled = true
            let inputs = try await admissionFiles()
            let conflicts = try await claims().introduced(by: rules, over: baseline)
            if !conflicts.isEmpty {
                throw CLICollectionConflictError(input: input, conflicts: conflicts, ruleName: rules[index].displayTitle)
            }
            do {
                try await validateCandidate?(rules)
            } catch {
                throw EnsureValidationError(message: error.localizedDescription)
            }
            try await recheckAdmission(inputs)
            try await store.saveRules(rules, replacing: revision)
            return rules[index].displayTitle
        }
    }

    public func disableRule(input: String) async throws -> String? {
        try await withMutation {
            let (snapshot, revision) = try await store.mutationSnapshot()
            var rules = snapshot
            guard let index = Self.commandIndex(for: input, in: rules) else {
                return nil
            }
            rules[index].isEnabled = false
            try await store.saveRules(rules, replacing: revision)
            return rules[index].displayTitle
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

package struct EnsureValidationError: LocalizedError {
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
        func validKey(_ key: String) -> Bool {
            guard !key.isEmpty, key == key.trimmingCharacters(in: .whitespacesAndNewlines),
                  key.count == 1 || !key.contains(where: { $0 == "(" || $0 == ")" }) else { return false }
            let canonical = KanataKeyConverter.convertToKanataKey(key)
            guard !KanataKeyConverter.convertToKanataSequence(canonical).hasPrefix("(macro ") else { return false }
            if let known = BackendCapabilityProfile.shared.knowsKey(canonical) { return known }
            return CustomRuleValidator.validKanataKeys.contains(canonical)
                || KanataKeyConverter.validKanataPassthrough.contains(canonical)
                || ["f21", "f22", "f23", "f24", "'", ";", ",", ".", "/", "-", "=", "[", "]", "\\", "`"].contains(canonical)
        }
        func validOutput(_ key: String) -> Bool {
            if validKey(key) || ["hyper", "meh"].contains(key.lowercased()) { return true }
            var rest = key[...]
            var seen = Set<String>()
            while let prefix = ["M-", "A-", "C-", "S-", "RA-", "RM-", "RC-", "RS-", "AG-"].first(where: { rest.prefix($0.count).uppercased() == $0 }) {
                guard seen.insert(prefix == "AG-" ? "RA-" : prefix).inserted else { return false }
                rest = rest.dropFirst(prefix.count)
                if validKey(String(rest)) { return true }
            }
            return false
        }
        guard input == input.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw EnsureValidationError(message: "Invalid input key.")
        }
        let chord = KanataKeyConverter.chordKeys(in: input)
        let keys = chord ?? [input]
        guard keys.allSatisfy(validKey), Set(keys.map(KanataKeyConverter.convertToKanataKey)).count == keys.count else {
            throw EnsureValidationError(message: "Invalid input key or chord.")
        }
        guard validOutput(output) else { throw EnsureValidationError(message: "Invalid output key.") }
        if let hold {
            guard timeout <= Int(UInt16.max) else { throw EnsureValidationError(message: "Tap timeout cannot exceed 65535 ms.") }
            guard chord == nil else {
                throw EnsureValidationError(message: "A chord cannot have a separate hold action. Choose one input key or omit --hold.")
            }
            guard validOutput(hold) else { throw EnsureValidationError(message: "Invalid hold key.") }
        }
    }

    private func action(_ key: String) -> KeyAction {
        switch key.lowercased() {
        case "hyper": return .hyper
        case "meh": return .meh
        default: break
        }
        var rest = key[...]
        var mods = ""
        while let prefix = ["M-", "A-", "C-", "S-", "RA-", "RM-", "RC-", "RS-", "AG-"].first(where: { rest.prefix($0.count).uppercased() == $0 }) {
            mods += prefix
            rest = rest.dropFirst(prefix.count)
        }
        return .keystroke(key: mods + KanataKeyConverter.convertToKanataKey(String(rest)))
    }

    fileprivate var rule: CustomRule {
        let tap = action(output)
        let behavior = hold.map {
            MappingBehavior.dualRole(DualRoleBehavior(tapAction: tap, holdAction: action($0), tapTimeout: timeout))
        }
        return CustomRule(input: input, action: tap, behavior: behavior)
    }

    fileprivate func updating(_ existing: CustomRule) -> CustomRule {
        var updated = existing
        updated.isEnabled = true
        updated.action = action(output)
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
