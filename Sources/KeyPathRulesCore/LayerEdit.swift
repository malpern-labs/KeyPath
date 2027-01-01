import Foundation

/// Deleting or renaming a layer changes its collections and its custom rules together.
/// The app and the command line both use this, so they cannot disagree about either.
package enum LayerEdit {
    /// How many collections and custom rules belonged to the layer.
    package struct Counts: Equatable, Sendable {
        package let collections: Int
        package let rules: Int
        package var isEmpty: Bool {
            collections == 0 && rules == 0
        }
    }

    package struct Refusal: LocalizedError, Equatable, Sendable {
        package let message: String
        package init(message: String) {
            self.message = message
        }

        package var errorDescription: String? {
            message
        }
    }

    /// Layers that KeyPath itself needs.
    package static func isBuiltIn(_ name: String) -> Bool {
        ["base", "nav", "launcher"].contains(RuleCollectionLayer(kanataName: name).kanataName)
    }

    /// The saved form of a name typed in a command, or a refusal. The config can't hold any other name.
    package static func checkedName(_ typed: String) throws -> String {
        let name = typed.lowercased()
        guard !name.isEmpty, name.allSatisfy(isAllowed) else {
            throw Refusal(message: "'\(typed)' can't be a layer name. Use letters, numbers, - and _.")
        }
        return name
    }

    /// The nearest name that can be saved, for a name typed in the app. Empty when there is none.
    package static func name(from typed: String) -> String {
        typed.lowercased().replacingOccurrences(of: " ", with: "_").filter(isAllowed)
    }

    private static func isAllowed(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-"
    }

    package static func remove(
        _ name: String, collections: inout [RuleCollection], rules: inout [CustomRule]
    ) throws -> Counts {
        guard !isBuiltIn(name) else { throw Refusal(message: "'\(name)' is a built-in layer and can't be deleted.") }
        let layer = RuleCollectionLayer(kanataName: name).kanataName
        let before = (collections.count, rules.count)
        collections.removeAll { $0.targetLayer.kanataName == layer }
        rules.removeAll { $0.targetLayer.kanataName == layer }
        return Counts(collections: before.0 - collections.count, rules: before.1 - rules.count)
    }

    /// Moves everything on a layer to a new, unused name.
    package static func rename(
        _ name: String, to newName: String, collections: inout [RuleCollection], rules: inout [CustomRule]
    ) throws -> Counts {
        for built in [name, newName] where isBuiltIn(built) {
            throw Refusal(message: "'\(built)' is a built-in layer, so it can't be used in a rename.")
        }
        let old = RuleCollectionLayer(kanataName: name).kanataName
        let new = try checkedName(newName)
        let onOld = Counts(collections: collections.count { $0.targetLayer.kanataName == old },
                           rules: rules.count { $0.targetLayer.kanataName == old })
        guard !onOld.isEmpty, old != new else { return onOld }
        guard !collections.contains(where: { $0.targetLayer.kanataName == new }),
              !rules.contains(where: { $0.targetLayer.kanataName == new })
        else { throw Refusal(message: "There is already a layer named '\(new)'.") }

        func moved(_ layer: RuleCollectionLayer) -> RuleCollectionLayer {
            layer.kanataName == old ? .custom(new) : layer
        }
        for index in collections.indices {
            collections[index].targetLayer = moved(collections[index].targetLayer)
            if let activator = collections[index].momentaryActivator {
                collections[index].momentaryActivator = MomentaryActivator(
                    input: activator.input, targetLayer: moved(activator.targetLayer), sourceLayer: moved(activator.sourceLayer)
                )
            }
        }
        for index in rules.indices {
            rules[index].targetLayer = moved(rules[index].targetLayer)
        }

        return onOld
    }

    /// Everything saved outside a layer's own collections and rules that can name a layer.
    package struct OtherSources: Sendable {
        package let appKeymaps: [AppKeymap]
        package let leader: LeaderKeyPreference
        /// Installed packs, and the older files holding what they put back when turned off.
        package let packs: [InstalledPackRecord]
        package let packSnapshots: [PackCollectionSnapshot]

        package init(
            appKeymaps: [AppKeymap], leader: LeaderKeyPreference,
            packs: [InstalledPackRecord], packSnapshots: [PackCollectionSnapshot]
        ) {
            self.appKeymaps = appKeymaps
            self.leader = leader
            self.packs = packs
            self.packSnapshots = packSnapshots
        }
    }

    /// Something outside a layer that still opens or names it.
    package enum User: Equatable, Sendable {
        case collection(String, isOn: Bool)
        case rule(input: String, isOn: Bool)
        case appRules(String)
        case leaderKey
        /// Settings the pack puts back when it is turned off.
        case pack(String)
    }

    /// Why a layer has to stay as it is.
    package enum Problem: Error, Equatable, Sendable {
        case partOfKeyPath(collection: String)
        case collectionInPack(collection: String, pack: String, packID: String)
        case ruleInPack(input: String, pack: String)
        case stillUsed([User])
    }

    /// Call after deleting or renaming. A key left holding the old layer would do nothing,
    /// and the generated config would not report it.
    package static func remainingUsers(
        _ name: String, collections: [RuleCollection], rules: [CustomRule], others: OtherSources
    ) throws -> [User] {
        let layer = RuleCollectionLayer(kanataName: name).kanataName
        var users = try collections.filter { try uses(layer, in: $0) }.map { User.collection($0.name, isOn: $0.isEnabled) }
        users += try rules.filter { try uses(layer, in: $0) }.map { .rule(input: $0.input, isOn: $0.isEnabled) }
        users += try others.appKeymaps.filter { try uses(layer, in: $0) }.map { .appRules($0.mapping.displayName) }
        if others.leader.targetLayer.kanataName == layer { users.append(.leaderKey) }
        let snapshots = others.packSnapshots + others.packs.compactMap(\.managedCollectionSnapshot)
        let packIDs = try others.packs.filter { try uses(layer, in: $0) }.map(\.packID)
            + snapshots.filter { try $0.entries.contains { try uses(layer, inSaved: $0.configurationJSON) } }.map(\.packID)
        users += Set(packIDs).sorted().map { .pack(PackRegistry.pack(id: $0)?.name ?? $0) }
        return users
    }

    /// Looks through the saved form, so a new kind of rule that names a layer is found too.
    private static func uses(_ layer: String, in value: some Encodable) throws -> Bool {
        try uses(layer, inSaved: JSONEncoder().encode(value))
    }

    private static func uses(_ layer: String, inSaved data: Data) throws -> Bool {
        try uses(layer, in: JSONSerialization.jsonObject(with: data), key: "", parent: "")
    }

    private static func uses(_ layer: String, in json: Any, key: String, parent: String) -> Bool {
        if let object = json as? [String: Any] {
            return object.contains { uses(layer, in: $0.value, key: $0.key, parent: key) }
        }
        if let list = json as? [Any] {
            return list.contains { uses(layer, in: $0, key: key, parent: parent) }
        }
        guard let text = (json as? String)?.lowercased() else { return false }
        if text == layer {
            // The one setting whose name says layer but whose value is not one.
            return key != "layerToggleMode" && [key, parent].contains { $0.lowercased().contains("layer") }
        }
        // Kanata text, such as (layer-while-held work), or a KeyPath link to a layer.
        guard text.hasPrefix("(") || text.hasPrefix("keypath://layer/") else { return false }
        return text.split { !isAllowed($0) }.contains { $0 == layer }
    }
}
