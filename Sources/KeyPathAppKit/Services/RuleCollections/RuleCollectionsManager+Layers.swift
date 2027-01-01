import Foundation
import KeyPathCore
import KeyPathRulesCore

/// What to tell someone who asks to delete a layer.
struct LayerDeletionPrompt: Equatable {
    let layer: String
    let title: String
    let message: String
    /// False when something has to change first, so there is only an OK button.
    let canDelete: Bool
}

extension RuleCollectionsManager {
    /// Refuses a delete or rename that would leave something naming a layer that is gone, or
    /// that a pack or KeyPath itself would undo. The app and the command line both use this.
    func checkLayerCanChange(
        _ name: String, before: (collections: [RuleCollection], rules: [CustomRule]),
        after: (collections: [RuleCollection], rules: [CustomRule])
    ) async throws {
        let layer = RuleCollectionLayer(kanataName: name).kanataName
        // KeyPath adds a missing collection back, and other settings expect its layer's name.
        if let own = RuleCollectionCatalog().originalCollections().first(where: { $0.targetLayer.kanataName == layer }) {
            throw LayerEdit.Problem.partOfKeyPath(collection: own.name)
        }
        for collection in before.collections where collection.targetLayer.kanataName == layer {
            if let owner = await installedPackTracker.packManagingCollection(collection.id) {
                throw LayerEdit.Problem.collectionInPack(collection: collection.name, pack: owner.packName, packID: owner.packID)
            }
        }
        for rule in before.rules where rule.targetLayer.kanataName == layer {
            guard let packID = rule.packSource, await installedPackTracker.isInstalled(packID: packID) else { continue }
            throw LayerEdit.Problem.ruleInPack(input: rule.input, pack: PackRegistry.pack(id: packID)?.name ?? packID)
        }
        try await checkNothingUses(name, collections: after.collections, rules: after.rules)
    }

    /// Refuses deleting a collection when that would take away a layer that something still opens.
    /// `after` is every collection without the deleted one.
    func checkCollectionCanBeDeleted(_ collection: RuleCollection, after: [RuleCollection]) async throws {
        if let owner = await installedPackTracker.packManagingCollection(collection.id) {
            throw LayerEdit.Problem.collectionInPack(collection: collection.name, pack: owner.packName, packID: owner.packID)
        }
        // KeyPath adds its own collections back, switched off, so their layers don't go away.
        guard !RuleCollectionCatalog().originalCollections().contains(where: { $0.id == collection.id }) else { return }
        let layer = collection.targetLayer.kanataName
        guard !LayerEdit.isBuiltIn(layer), !after.contains(where: { $0.targetLayer.kanataName == layer }),
              !customRules.contains(where: { $0.targetLayer.kanataName == layer })
        else { return }
        try await checkNothingUses(layer, collections: after, rules: customRules)
    }

    private func checkNothingUses(_ layer: String, collections: [RuleCollection], rules: [CustomRule]) async throws {
        let users = try await LayerEdit.remainingUsers(layer, collections: collections, rules: rules, others: otherLayerSources())
        guard users.isEmpty else { throw LayerEdit.Problem.stillUsed(users) }
    }

    /// What else can name a layer. An unreadable file stops the change.
    private func otherLayerSources() async throws -> LayerEdit.OtherSources {
        let directory = URL(fileURLWithPath: configurationService.configDirectory)
        let appStore = AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json"))
        let apps: [AppKeymap]
        do { apps = try await appStore.loadForMutation() }
        catch { throw await RuleSourceUnreadableError(fileURL: appStore.persistenceURL, reason: error.localizedDescription) }
        let packs = await installedPackTracker.allInstalled()
        let snapshots = try packs.compactMap { try PackCollectionSnapshot.loadForMutation(for: $0.packID, configDirectory: directory) }
        return LayerEdit.OtherSources(
            appKeymaps: apps, leader: preferencesService.leaderKeyPreference, packs: packs, packSnapshots: snapshots
        )
    }

    /// The rules without this layer, after checking that nothing else needs it.
    private func rulesWithoutLayer(_ name: String) async throws -> (collections: [RuleCollection], rules: [CustomRule]) {
        var after = (collections: ruleCollections, rules: customRules)
        _ = try LayerEdit.remove(name, collections: &after.collections, rules: &after.rules)
        try await checkLayerCanChange(name, before: (ruleCollections, customRules), after: after)
        return after
    }

    /// The question to ask before deleting a layer, or the reason it has to stay.
    func layerDeletionPrompt(_ name: String) async -> LayerDeletionPrompt {
        do {
            _ = try await rulesWithoutLayer(name)
        } catch {
            return Self.layerRefusal(name, error)
        }
        let layer = RuleCollectionLayer(kanataName: name).kanataName
        let count = customRules.count { $0.targetLayer.kanataName == layer }
            + ruleCollections.filter { $0.targetLayer.kanataName == layer }
            .reduce(0) { $0 + KanataConfiguration.effectiveMappings(for: $1).count }
        let message = switch count {
        case 0: String(localized: "This can't be undone.")
        case 1: String(localized: "Its 1 rule will be deleted too. This can't be undone.")
        default: String(localized: "Its \(count) rules will be deleted too. This can't be undone.")
        }
        return LayerDeletionPrompt(
            layer: name, title: String(localized: "Delete the \(LayerInfo.displayName(for: name)) layer?"), message: message, canDelete: true
        )
    }

    /// Deletes a layer with its collections and custom rules.
    /// - Returns: The reason, when the layer has to stay. The rules can change after the question was asked.
    @discardableResult
    func removeLayer(_ name: String) async -> LayerDeletionPrompt? {
        await withRuleMutation(failure: nil) { [self] permit in
            guard let snapshot = await recoverAndSnapshotRuleState(mutationPermit: permit) else { return nil }
            do {
                (ruleCollections, customRules) = try await rulesWithoutLayer(name)
            } catch {
                AppLogger.shared.warn("⚠️ [RuleCollections] Kept layer '\(name)': \(error)")
                return Self.layerRefusal(name, error)
            }
            refreshLayerIndicatorState()
            if await commitRuleMutation(snapshot: snapshot, mutationPermit: permit) {
                AppLogger.shared.log("🗑️ [RuleCollections] Removed layer '\(name)'")
            }
            return nil
        }
    }

    private static func layerRefusal(_ name: String, _ error: Error) -> LayerDeletionPrompt {
        let shown = LayerInfo.displayName(for: name)
        var title = String(localized: "\(shown) can't be deleted yet")
        let message: String
        switch error as? LayerEdit.Problem {
        case let .partOfKeyPath(collection):
            title = String(localized: "\(shown) can't be deleted")
            message = String(localized: "It's part of KeyPath's \(collection) rules. Turn those off instead.")
        case let .collectionInPack(collection, pack, _):
            message = String(localized: "\(collection) belongs to the \(pack) pack. Turn that pack off first.")
        case let .ruleInPack(input, pack):
            message = String(localized: "The rule for \(KeyDisplayFormatter.format(input)) belongs to the \(pack) pack. Turn that pack off first.")
        case let .stillUsed(users):
            let names = users.map(description(of:)).formatted(.list(type: .and))
            let isOneThing = switch users.first {
            case .rule, .leaderKey: users.count == 1
            default: false
            }
            message = isOneThing
                ? String(localized: "It's still used by \(names). Change that first.")
                : String(localized: "It's still used by \(names). Change those first.")
        case nil:
            message = error.localizedDescription
        }
        return LayerDeletionPrompt(layer: name, title: title, message: message, canDelete: false)
    }

    private static func description(of user: LayerEdit.User) -> String {
        switch user {
        case let .collection(name, isOn):
            isOn ? String(localized: "the \(name) rules") : String(localized: "the \(name) rules (turned off)")
        case let .rule(input, isOn):
            isOn ? String(localized: "the rule for \(KeyDisplayFormatter.format(input))")
                : String(localized: "the rule for \(KeyDisplayFormatter.format(input)) (turned off)")
        case let .appRules(app): String(localized: "the app rules for \(app)")
        case .leaderKey: String(localized: "the Leader key")
        case let .pack(pack): String(localized: "settings the \(pack) pack will put back")
        }
    }
}
