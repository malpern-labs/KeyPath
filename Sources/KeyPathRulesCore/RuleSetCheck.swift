import Foundation
import KeyPathCore

/// Everything saved that the configuration is made from, apart from app rules and the Leader.
package struct RuleSet: Sendable {
    package var collections: [RuleCollection]
    package var customRules: [CustomRule]

    package init(collections: [RuleCollection], customRules: [CustomRule]) {
        self.collections = collections
        self.customRules = customRules
    }
}

/// Rules that passed `RuleSetCheck.accept`, the only place that can make one. The facades
/// build what they save from this, so a command cannot save rules that were not checked.
struct AcceptedRuleSet: Sendable {
    let rules: RuleSet

    fileprivate init(_ rules: RuleSet) {
        self.rules = rules
    }
}

/// The one check before a command saves rules, collections or layers: make the whole
/// configuration and ask the engine. Only a problem that the change adds is refused.
package struct RuleSetCheck: Sendable {
    package typealias Engine = @Sendable (String) async -> KanataHostBridgeValidationResult

    /// The saved half that a command does not change itself.
    let collections: @Sendable () async throws -> [RuleCollection]
    let customRules: @Sendable () async throws -> [CustomRule]
    let leader: @Sendable () async -> LeaderKeyPreference
    /// The saved app rules, or those an import is about to save.
    private var appRules: @Sendable () async throws -> [AppKeymap]
    private let directory: URL
    let service: @Sendable () async -> ConfigurationService
    let engine: Engine

    /// `engine` replaces the bundled one in tests, which have no engine library.
    package init(
        directory: URL,
        service: (@Sendable () async -> ConfigurationService)? = nil,
        collections: (@Sendable () async throws -> [RuleCollection])? = nil,
        leader: (@Sendable () async -> LeaderKeyPreference)? = nil,
        engine: Engine? = nil
    ) {
        let service = service ?? { await MainActor.run { ConfigurationService(configDirectory: directory.path) } }
        self.directory = directory
        appRules = { try await Self.savedAppRules(in: directory) }
        self.service = service
        // Refuse an unreadable file rather than check against the defaults.
        self.collections = collections ?? {
            try await RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")).loadCollectionsForEditing()
        }
        customRules = {
            let url = directory.appendingPathComponent("CustomRules.json")
            do { return try await CustomRulesStore(fileURL: url).snapshotForEditing().rules }
            catch { throw RuleSourceUnreadableError(fileURL: url, reason: error.localizedDescription) }
        }
        self.leader = leader ?? { await service().currentLeaderPreference }
        self.engine = engine ?? { await service().engineAnswer($0) }
    }

    func accept(customRules after: [CustomRule], replacing before: [CustomRule]) async throws -> AcceptedRuleSet {
        try await accept(other: collections) { collections, isNew in
            RuleSet(collections: collections, customRules: isNew ? after : before)
        }
    }

    func accept(collections after: [RuleCollection], replacing before: [RuleCollection]) async throws -> AcceptedRuleSet {
        try await accept(other: customRules) { customRules, isNew in
            RuleSet(collections: isNew ? after : before, customRules: customRules)
        }
    }

    private func accept<Other>(
        other: () async throws -> [Other], _ ruleSet: ([Other], _ isNew: Bool) -> RuleSet
    ) async throws -> AcceptedRuleSet {
        do {
            let other = try await other()
            try await refuseAddedProblem(ruleSet(other, true), replacing: ruleSet(other, false))
        } catch let error as RuleSourceUnreadableError {
            // Turning something off must work even while the other file is damaged.
            guard ruleSet([], true).added(to: ruleSet([], false)).isEmpty else { throw error }
        }
        return AcceptedRuleSet(ruleSet([], true))
    }

    // MARK: - What the change adds

    private func refuseAddedProblem(_ after: RuleSet, replacing before: RuleSet) async throws {
        let added = after.added(to: before)
        if !added.isEmpty { try await refuseAddedConflict(after, replacing: before, added: added) }

        switch await answer(for: after) {
        case .valid: return
        case let .unavailable(reason):
            // Saving unchecked is how one typo blocked every later change, so wait for the engine.
            // Turning things off goes ahead: it is how a person repairs rules, and adds nothing to check.
            guard added.isEmpty else {
                throw RefusedChangeError(names: after.names(added), problem: .notChecked(reason))
            }
            return
        case let .invalid(reason):
            let worked = await answer(for: before) == .valid
            if added.isEmpty {
                guard worked else { return }
                throw RefusedChangeError(names: before.names(before.added(to: after)), problem: .refused(reason))
            }
            // When the saved rules were already refused, compare with the ones that do work.
            var check = self
            if !worked, await answer(for: after.keeping([])) != .valid {
                // Not even an empty set works, so the fault is in another file.
                check = check.apartFromOtherFiles()
            }
            let kept = after.enabled.subtracting(added)
            let working = worked ? kept : await check.working(kept.sorted(), beside: [], in: after)
            let good = await check.working(added.sorted(), beside: working, in: after)
            guard let first = added.subtracting(good).min() else { return }
            let names = after.names(added.subtracting(good))
            if let key = after.unknownKey(at: first) {
                throw RefusedChangeError(names: names, problem: .unknownKey(key.name, label: key.label))
            }
            // The first answer can be about rules that were already broken.
            guard case let .invalid(own) = await check.answer(for: after.keeping(good.union([first]))) else {
                throw RefusedChangeError(names: names, problem: .refused(reason))
            }
            throw RefusedChangeError(names: names, problem: .refused(own))
        }
    }

    /// Names both owners of a key, which the engine's answer does not.
    private func refuseAddedConflict(_ after: RuleSet, replacing before: RuleSet, added: Set<Int>) async throws {
        let (variants, leader) = await generationInputs(after.collections)
        let (earlier, earlierLeader) = await generationInputs(before.collections)
        for (new, old) in zip(variants, earlier) {
            func conflicts(_ rules: [CustomRule], _ collections: [RuleCollection], _ leader: LeaderKeyPreference) -> [KeyPathError.MappingConflictInfo] {
                AdmissionEngine.mappingConflicts(
                    in: ConfigurationService.globalCollections(rules.asRuleCollections() + collections), leaderKey: leader
                )
            }
            let known = conflicts(before.customRules, old, earlierLeader)
            // A clash that lost an owner is not new, so one of several can be fixed at a time.
            let found = conflicts(after.customRules, new, leader).filter { conflict in
                !known.contains { $0.covers(conflict) }
            }
            guard let first = found.first else { continue }
            let names = after.names(added)
            throw CLICollectionConflictError(
                input: first.inputKey, conflicts: found,
                ruleName: names.first { first.conflictingCollections.contains($0) } ?? ""
            )
        }
    }

    /// Apply moves the Leader's activators in memory only. The app's next save uses the
    /// file, so rules must fit both: the collections as applied, then as saved.
    func generationInputs(_ collections: [RuleCollection]) async -> (variants: [[RuleCollection]], leader: LeaderKeyPreference) {
        let current = await leader()
        let (reconciled, change) = LeaderKeyPreference.reconciledForGeneration(collections, current: current)
        return ([reconciled, collections], change ?? current)
    }

    /// The items that work together with `base`, found by halving so one bad rule costs few tries.
    private func working(_ items: [Int], beside base: Set<Int>, in rules: RuleSet) async -> Set<Int> {
        guard !items.isEmpty else { return base }
        let all = base.union(items)
        if await answer(for: rules.keeping(all)) == .valid { return all }
        guard items.count > 1 else { return base }
        let half = items.count / 2
        let first = await working(Array(items.prefix(half)), beside: base, in: rules)
        return await working(Array(items.dropFirst(half)), beside: first, in: rules)
    }

    // MARK: - Asking the engine

    private func answer(for rules: RuleSet) async -> KanataHostBridgeValidationResult {
        do {
            let (variants, leader) = await generationInputs(rules.collections)
            let appRules = try await appRules()
            let configuration = try await service().generateConfiguration(
                ruleCollections: variants[0], customRules: rules.customRules,
                appSpecificKeys: ConfigurationService.appSpecificKeys(in: appRules), leaderKeyPreference: leader
            )
            return await engine(Self.includingAppRules(configuration.content, appRules))
        } catch { return .invalid(reason: error.localizedDescription) }
    }

    /// The engine reads an include beside the file it is given. A check uses a temporary
    /// file, so put the app rules in the text instead.
    package static func includingAppRules(_ content: String, _ appRules: [AppKeymap]) -> String {
        content.replacingOccurrences(of: "(include keypath-apps.kbd)", with: AppConfigGenerator.generate(from: appRules))
    }

    package static func savedAppRules(in directory: URL) async throws -> [AppKeymap] {
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).loadForMutation()
    }

    /// The same check as if `keymaps` were already imported. Throws if they clash with saved ones.
    func addingAppRules(_ keymaps: [AppKeymap]) async throws -> Self {
        guard !keymaps.isEmpty else { return self }
        var merged = try await appRules()
        try AppKeymapStore.importKarabinerKeymaps(keymaps, into: &merged)
        var copy = self
        copy.appRules = { [merged] in merged }
        return copy
    }

    /// The same check without app rules, devices or handwritten parts.
    private func apartFromOtherFiles() -> Self {
        let leader = leader
        return Self(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("keypath-check-\(UUID().uuidString)"),
            leader: { await leader() }, engine: engine
        )
    }
}

extension ConfigurationService {
    /// What the engine says about `config`, leaving the person's folder alone.
    func engineAnswer(_ config: String) async -> KanataHostBridgeValidationResult {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("keypath-check-\(UUID().uuidString).kbd")
        defer { try? FileManager.default.removeItem(at: file) }
        do { try await writeFileURLAsync(string: config, to: file) }
        catch { return .unavailable(reason: error.localizedDescription) }
        return engineAnswer(at: file)
    }

    func engineAnswer(at file: URL) -> KanataHostBridgeValidationResult {
        SessionCapsRuntimeSupport.validate(
            configPath: file.path, runtimeHost: sessionValidationRuntimeHost, requireSelection: false
        ).result
    }
}

// MARK: - Comparing rule sets

private extension KeyPathError.MappingConflictInfo {
    /// The same key and layer, and every owner in `other` is already one here. Two owners can share a name.
    func covers(_ other: Self) -> Bool {
        var owners = conflictingCollections
        return inputKey == other.inputKey && layer == other.layer && other.conflictingCollections.allSatisfy { owner in
            owners.firstIndex(of: owner).map { owners.remove(at: $0) } != nil
        }
    }
}

private extension RuleCollection {
    /// On or off, it puts nothing in the configuration.
    var isEmpty: Bool {
        switch configuration {
        case .list, .table: mappings.isEmpty && momentaryActivator == nil
        default: false
        }
    }
}

/// Items are numbered: the collections first, then the custom rules. A saved file can repeat an ID.
private extension RuleSet {
    var enabled: Set<Int> {
        Set(collections.indices.filter { collections[$0].isEnabled })
            .union(customRules.indices.filter { customRules[$0].isEnabled }.map { $0 + collections.count })
    }

    /// What is on here and was not on, just like this, before. Names and notes change nothing,
    /// and neither does an empty collection.
    func added(to before: RuleSet) -> Set<Int> {
        let oldCollections = before.collections.filter(\.isEnabled).map(Self.unnamed)
        let oldRules = before.customRules.filter(\.isEnabled).map(Self.unnamed)
        return enabled.filter { item in
            item < collections.count
                ? !collections[item].isEmpty && !oldCollections.contains(Self.unnamed(collections[item]))
                : !oldRules.contains(Self.unnamed(customRules[item - collections.count]))
        }
    }

    private static func unnamed(_ collection: RuleCollection) -> RuleCollection {
        var copy = collection
        (copy.name, copy.summary, copy.icon, copy.tags, copy.activationHint) = ("", "", nil, [], nil)
        return copy
    }

    private static func unnamed(_ rule: CustomRule) -> CustomRule {
        var copy = rule
        (copy.title, copy.notes, copy.createdAt) = ("", nil, .distantPast)
        return copy
    }

    /// The same set with everything else turned off.
    func keeping(_ items: Set<Int>) -> RuleSet {
        var copy = self
        for item in enabled.subtracting(items) {
            if item < collections.count { copy.collections[item].isEnabled = false }
            else { copy.customRules[item - collections.count].isEnabled = false }
        }
        return copy
    }

    func names(_ items: Set<Int>) -> [String] {
        items.sorted().map { $0 < collections.count ? collections[$0].name : customRules[$0 - collections.count].displayTitle }
    }

    /// A likely cause to name once the engine has refused an item. It never decides:
    /// the engine accepts names that this list does not have.
    func unknownKey(at item: Int) -> (name: String, label: String)? {
        let mappings = item < collections.count
            ? KanataConfiguration.effectiveMappings(for: collections[item])
            : [customRules[item - collections.count].asKeyMapping()]
        for mapping in mappings {
            if KanataKeyConverter.chordKeys(in: mapping.input) == nil, !CustomRuleValidator.isValidKey(mapping.input) {
                return (mapping.input, "input")
            }
            if case let .dualRole(tapHold) = mapping.behavior, let key = Self.unknownKey(in: tapHold.holdAction) { return (key, "hold") }
            if let key = Self.unknownKey(in: mapping.action) { return (key, "output") }
        }
        return nil
    }

    private static func unknownKey(in action: KeyAction) -> String? {
        // "(multi a b)" is a whole action, not a list of keys. Only the engine can say what is wrong in it.
        guard case let .keystroke(output) = action, !CustomRuleValidator.isValidKey(output),
              !output.trimmingCharacters(in: .whitespaces).hasPrefix("(") else { return nil }
        let keys = CustomRuleValidator.tokenize(output)
        return keys.isEmpty ? output : keys.first { key in
            !CustomRuleValidator.isValidKey(key.replacing(/^([CAMS]-)+/, with: ""))
        }
    }
}

// MARK: - Refusal

/// A command's change was refused before anything was saved.
public struct RefusedChangeError: LocalizedError, CustomStringConvertible, Sendable {
    public enum Problem: Equatable, Sendable {
        /// `label` says where the name was: "input", "output" or "hold".
        case unknownKey(String, label: String)
        case refused(String)
        case notChecked(String)
    }

    /// The rules or collections that were refused.
    public let names: [String]
    public let problem: Problem

    public var description: String {
        let subject = names.map { "'\($0)'" }.joined(separator: ", ")
        func sentence(_ reason: String) -> String {
            reason.hasSuffix(".") ? reason : reason + "."
        }
        return switch problem {
        case let .unknownKey(key, label): "Invalid \(label) key: '\(key)' in \(subject). Nothing was saved."
        case let .refused(reason): "KeyPath can't run this change to \(subject): \(sentence(reason)) Nothing was saved."
        case let .notChecked(reason): "KeyPath couldn't check this change to \(subject): \(sentence(reason)) Nothing was saved."
        }
    }

    public var errorDescription: String? {
        description
    }
}
