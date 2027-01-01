import Foundation

/// Everything saved about collections and custom rules, read together.
/// Anything that shows rules starts here, so that one screen can't forget what another counts.
package struct SavedRules: Equatable, Sendable {
    package let collections: [RuleCollection]
    package let customRules: [CustomRule]

    package init(collections: [RuleCollection], customRules: [CustomRule]) {
        self.collections = collections
        self.customRules = customRules
    }

    package static func load(
        collections: RuleCollectionStore = .shared, customRules: CustomRulesStore = .shared
    ) async -> SavedRules {
        await SavedRules(collections: collections.loadCollections(), customRules: customRules.loadRules())
    }

    package var enabledCollections: [RuleCollection] {
        collections.filter(\.isEnabled)
    }

    /// Collections and custom rules that are on, in one list.
    package var enabled: [RuleCollection] {
        enabledCollections + customRules.asRuleCollections().filter(\.isEnabled)
    }

    package var launcher: LauncherGridConfig? {
        collections.first { $0.id == RuleCollectionIdentifier.launcher }?.configuration.launcherGridConfig
    }

    /// The layers that rules which are on belong to or open, and the two that are always there.
    package var layersInUse: Set<String> {
        layers(enabledCollections, customRules.filter(\.isEnabled)).union([RuleCollectionLayer.navigation.kanataName])
    }

    /// Every layer with a collection or a rule, on or off.
    package var allLayers: Set<String> {
        layers(collections, customRules)
    }

    private func layers(_ collections: [RuleCollection], _ rules: [CustomRule]) -> Set<String> {
        var names: Set = [RuleCollectionLayer.base.kanataName]
        for collection in collections {
            names.insert(collection.targetLayer.kanataName)
            if let activator = collection.momentaryActivator { names.insert(activator.targetLayer.kanataName) }
        }
        names.formUnion(rules.map(\.targetLayer.kanataName))
        return names
    }
}
