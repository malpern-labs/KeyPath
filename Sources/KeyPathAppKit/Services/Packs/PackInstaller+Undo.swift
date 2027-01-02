import Foundation
import KeyPathCore
import KeyPathRulesCore

/// What one press of a pack's switch changed: its own rules, and everything it turned
/// off to make room for them. Undo puts back exactly this.
struct PackChange: Equatable, Sendable {
    struct State: Equatable, Sendable {
        var rules: RuleCollectionsManager.RuleStateSnapshot
        var packs: [String: InstalledPackRecord]
    }

    let packID: String
    var before: State
    var after: State

    /// Replacing a pack takes two steps, and one Undo goes back past both. What was changed
    /// elsewhere in between stays, unless it changed what the first step did.
    @MainActor
    func following(_ earlier: PackChange?) -> PackChange {
        guard let earlier, let before = earlier.takenOut(of: before) else { return self }
        return PackChange(packID: packID, before: before, after: after)
    }

    /// `state` as it would be without this change, or nil if what it changed was changed again.
    @MainActor
    private func takenOut(of state: State) -> State? {
        guard let collections = RuleCollectionsManager.revertingRemapChanges(
            state.rules.collections, before: before.rules.collections, after: after.rules.collections
        ), let customRules = RuleCollectionsManager.revertingRemapChanges(
            state.rules.customRules, before: before.rules.customRules, after: after.rules.customRules
        ), let records = recordsToChange(in: state) else { return nil }
        var packs = state.packs.filter { !records.removed.contains($0.key) }
        for record in records.restored {
            packs[record.packID] = record
        }
        return State(rules: .init(collections: collections, customRules: customRules), packs: packs)
    }

    /// Choosing an option on a pack saves after turning it on, and that save can turn
    /// other rules off too. One Undo covers both. The pack's own new settings are left out,
    /// because turning a pack off keeps them.
    func including(_ edit: PackChange) -> PackChange {
        guard keepingOwnSettings(in: edit.before) == after else { return self }
        return PackChange(packID: packID, before: before, after: keepingOwnSettings(in: edit.after))
    }

    /// `state`, but with the pack's own rules and record as this change left them.
    private func keepingOwnSettings(in state: State) -> State {
        var state = state
        if let own = PackRegistry.pack(id: packID)?.associatedCollectionID,
           let index = state.rules.collections.firstIndex(where: { $0.id == own }),
           let ours = after.rules.collections.first(where: { $0.id == own }),
           ours.isEnabled == state.rules.collections[index].isEnabled
        {
            state.rules.collections[index] = ours
        }
        for (index, rule) in state.rules.customRules.enumerated() where rule.packSource == packID {
            if let ours = after.rules.customRules.first(where: { $0.id == rule.id }) { state.rules.customRules[index] = ours }
        }
        if state.packs[packID] != nil, let ours = after.packs[packID] { state.packs[packID] = ours }
        return state
    }
}

extension PackInstaller {
    /// Run a change to a pack and note what it did. Nothing else can save in between.
    func recordingChange(
        to packID: String, turningOff: Bool = false, manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker = .shared,
        _ change: @escaping @MainActor @Sendable (ConfigurationOperationGate.Permit) async throws -> Void
    ) async throws -> PackChange {
        try await manager.withStagedRuleMutation { @MainActor [self] permit in
            if turningOff {
                _ = try await recoverForTurningOff(manager: manager, tracker: installedPackTracker, permit: permit)
            } else {
                try await recoverAndValidateState(manager: manager, tracker: installedPackTracker, permit: permit)
            }
            let before = try await state(manager: manager, tracker: installedPackTracker)
            try await change(permit)
            return try await PackChange(packID: packID, before: before, after: state(manager: manager, tracker: installedPackTracker))
        }
    }

    /// Turn packs off so that `packID` can be turned on. All of them go in one turn: a save between two
    /// would part them, and Cancel and Undo would bring back only the last. If one refuses, `madeRoom`
    /// still hears of those that are off.
    func makeRoom(
        for packID: String, turningOff packs: [String], manager: RuleCollectionsManager,
        installedPackTracker: InstalledPackTracker = .shared, madeRoom: (PackChange) -> Void
    ) async throws {
        let refused = Refusal()
        let change = try await recordingChange(to: packID, manager: manager, installedPackTracker: installedPackTracker) { [self] permit in
            do {
                for pack in packs {
                    try await uninstall(packID: pack, manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit)
                }
            } catch {
                refused.error = error
            }
        }
        if change.before != change.after { madeRoom(change) }
        if let error = refused.error { throw error }
    }

    @MainActor
    private final class Refusal {
        var error: Error?
    }

    /// Put back what a change replaced, in one save. Newer edits win: returns nil, having
    /// changed nothing, when something it would put back was changed since.
    func undo(
        _ change: PackChange, manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker = .shared
    ) async throws -> PackChange? {
        // A pack that only shows something has no rules to save.
        if change.before.rules == change.after.rules, let pack = PackRegistry.pack(id: change.packID), pack.visualOnly,
           change.before.packs.filter({ $0.key != pack.id }) == change.after.packs.filter({ $0.key != pack.id })
        {
            let previous = change.before.packs[pack.id]
            return try await recordingChange(to: pack.id, manager: manager, installedPackTracker: installedPackTracker) { [self] permit in
                _ = try await setVisualPackEnabled(
                    pack, enabled: previous != nil, quickSettingValues: previous?.quickSettingValues,
                    manager: manager, installedPackTracker: installedPackTracker, mutationPermit: permit
                )
            }
        }
        do {
            return try await recordingChange(to: change.packID, manager: manager, installedPackTracker: installedPackTracker) { [self] permit in
                let current = try await state(manager: manager, tracker: installedPackTracker)
                let wanted = change.keepingOwnEdits(in: current)
                guard let packs = wanted.recordsToChange(in: current) else { throw NewerChange() }
                let result = await manager.revertRules(
                    before: wanted.before.rules, after: wanted.after.rules,
                    packRecord: { _ in .init(tracker: installedPackTracker, restoring: packs.restored, removing: packs.removed) },
                    mutationPermit: permit
                )
                guard let result else { throw NewerChange() }
                guard result.success else {
                    throw result.error ?? InstallError.saveFailed(String(localized: "Pack change could not be committed"))
                }
            }
        } catch is NewerChange {
            return nil
        }
    }

    func currentState(manager: RuleCollectionsManager, installedPackTracker: InstalledPackTracker = .shared) async throws -> PackChange.State {
        try await recordingChange(to: "", manager: manager, installedPackTracker: installedPackTracker) { _ in }.after
    }

    private struct NewerChange: Error {}

    private func state(manager: RuleCollectionsManager, tracker: InstalledPackTracker) async throws -> PackChange.State {
        var rules = manager.snapshotRuleState()
        rules.customRules = try await manager.customRulesStore.rulesInPersistenceFormat(rules.customRules)
        let configDirectory = URL(fileURLWithPath: manager.configurationService.configDirectory, isDirectory: true)
        var packs: [String: InstalledPackRecord] = [:]
        for var record in await tracker.allInstalled() {
            // Older versions kept the replaced settings in a file, which turning the pack off deletes.
            if record.managedCollectionSnapshot == nil, let pack = PackRegistry.pack(id: record.packID), pack.isSystemPack {
                record.managedCollectionSnapshot = Self.keptSnapshot(for: pack, record: record, configDirectory: configDirectory)
            }
            packs[record.packID] = record
        }
        return .init(rules: rules, packs: packs)
    }
}

private extension PackChange {
    /// Someone can adjust a pack while its Undo is still showing. Undo then turns the pack
    /// off and keeps the adjustment for next time, as its switch does.
    func keepingOwnEdits(in current: State) -> PackChange {
        guard before.packs[packID] == nil, after.packs[packID] != nil, let pack = PackRegistry.pack(id: packID) else { return self }
        var wanted = self
        if let own = pack.associatedCollectionID,
           let now = current.rules.collections.first(where: { $0.id == own }),
           let was = before.rules.collections.firstIndex(where: { $0.id == own }),
           let became = after.rules.collections.firstIndex(where: { $0.id == own }),
           now != after.rules.collections[became], now.isEnabled == after.rules.collections[became].isEnabled
        {
            wanted.before.rules.collections[was] = PackPlan.undoing(
                now, wasOn: before.rules.collections[was].isEnabled, record: current.packs[packID]
            )
            wanted.after.rules.collections[became] = now
        }
        for (index, rule) in after.rules.customRules.enumerated() where rule.packSource == packID {
            if let now = current.rules.customRules.first(where: { $0.id == rule.id }) { wanted.after.rules.customRules[index] = now }
        }
        if let now = current.packs[packID] { wanted.after.packs[packID] = now }
        return wanted
    }

    func recordsToChange(in current: State) -> (restored: [InstalledPackRecord], removed: Set<String>)? {
        let changed = Set(before.packs.keys).union(after.packs.keys).filter { before.packs[$0] != after.packs[$0] }
        guard changed.allSatisfy({ current.packs[$0] == after.packs[$0] }) else { return nil }
        return (changed.sorted().compactMap { before.packs[$0] }, changed.filter { before.packs[$0] == nil })
    }
}
