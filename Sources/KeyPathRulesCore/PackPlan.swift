import Foundation

/// What turning a pack on or off does to the saved rules, worked out without saving anything.
/// `PackInstaller` asks here, then saves, so the preview and the change come from one answer.
/// AdmissionEngine decides conflicts.
package struct PackPlan: Sendable {
    package let pack: Pack

    package init(_ pack: Pack) {
        self.pack = pack
    }

    /// The collections with the pack turned on.
    package func turningOn(
        in current: [RuleCollection],
        associatedCollectionConfiguration: RuleCollectionConfiguration? = nil,
        chooseRecommended: (ManagedCollectionDefault, RuleCollection, RuleCollectionConfiguration?) -> Bool = { _, _, _ in true }
    ) -> [RuleCollection] {
        guard !pack.managedCollectionIDs.isEmpty else { return current }
        let catalog = RuleCollectionCatalog().defaultCollections()
        var collections = current

        func ensureIndex(for id: UUID) -> Int? {
            if let index = collections.firstIndex(where: { $0.id == id }) { return index }
            guard let collection = catalog.first(where: { $0.id == id }) else { return nil }
            collections.append(collection)
            return collections.count - 1
        }

        if let associated = pack.associatedCollectionID, let index = ensureIndex(for: associated) {
            if let associatedCollectionConfiguration {
                collections[index].configuration = associatedCollectionConfiguration
            }
            collections[index].isEnabled = true
        }

        for managed in pack.managedDefaults {
            guard let index = ensureIndex(for: managed.collectionID) else { continue }
            if let recommended = managed.defaultConfiguration,
               chooseRecommended(managed, collections[index], catalog.first { $0.id == managed.collectionID }?.configuration)
            {
                collections[index].configuration = recommended
            }

            if managed.disableOnInstall {
                collections[index].isEnabled = false
            } else if managed.enableOnInstall {
                collections[index].isEnabled = true
            }
        }

        return collections
    }

    /// Packs whose rules this pack turns off.
    package var packsTurnedOff: Set<String> {
        let disabledCollections = Set(pack.managedDefaults.filter(\.disableOnInstall).map(\.collectionID))
        guard !disabledCollections.isEmpty else { return [] }
        return Set(PackRegistry.starterKit.compactMap { other in
            guard other.id != pack.id, !other.visualOnly, !other.isSystemPack,
                  let collectionID = other.associatedCollectionID, disabledCollections.contains(collectionID)
            else { return nil }
            return other.id
        })
    }

    /// What turning the pack off gives back. When the pack is turned on again, anything still
    /// as the pack set it keeps its earlier value; anything changed since is saved as it is now.
    package func snapshot(
        of collections: [RuleCollection],
        keeping kept: PackCollectionSnapshot? = nil
    ) throws -> PackCollectionSnapshot {
        let encoder = JSONEncoder()
        var entries: [PackCollectionSnapshot.Entry] = []

        for managed in pack.managedDefaults {
            let collection = collections.first { $0.id == managed.collectionID }
            var entry = try PackCollectionSnapshot.Entry(
                collectionID: managed.collectionID,
                wasEnabled: collection?.isEnabled ?? false,
                configurationJSON: encoder.encode(collection?.configuration ?? .list)
            )
            if let collection, let earlier = kept?.entries.first(where: { $0.collectionID == managed.collectionID }),
               let earlierConfiguration = try? JSONDecoder().decode(RuleCollectionConfiguration.self, from: earlier.configurationJSON)
            {
                let isAsThePackSetIt = collection.configuration == managed.defaultConfiguration
                if isAsThePackSetIt {
                    entry.configurationJSON = earlier.configurationJSON
                }
                // Someone who has changed the rule since is using it, so it stays on or off as it is.
                let isUnedited = isAsThePackSetIt || managed.defaultConfiguration == nil || collection.configuration == earlierConfiguration
                let packLeftItOn = managed.enableOnInstall && !managed.disableOnInstall
                // The pack's own rules are off here because the pack is, not by choice.
                if collection.id == pack.associatedCollectionID || (isUnedited && collection.isEnabled == packLeftItOn) {
                    entry.wasEnabled = earlier.wasEnabled
                }
            }
            entries.append(entry)
        }

        return PackCollectionSnapshot(packID: pack.id, entries: entries)
    }

    /// The pack's collections without the bindings someone chose to skip.
    package func omitting(
        _ bindings: Set<PackInstallPreview.Binding>, from collections: [RuleCollection]
    ) -> [RuleCollection] {
        guard !bindings.isEmpty else { return collections }
        let owned = Set(pack.managedCollectionIDs)
        return collections.map { collection in
            guard owned.contains(collection.id) else { return collection }
            var result = collection
            switch collection.configuration {
            case .list, .table:
                result.mappings.removeAll { bindings.contains(.mapping(collectionID: collection.id, input: $0.input)) }
            case var .chordGroups(config):
                for group in config.groups.indices {
                    for chord in config.groups[group].chords.indices
                        where bindings.contains(.chord(collectionID: collection.id, chordID: config.groups[group].chords[chord].id))
                    {
                        config.groups[group].chords[chord].isEnabled = false
                    }
                }
                result.configuration = .chordGroups(config)
            default:
                break
            }
            return result
        }
    }

    /// What to remember so that turning the pack off can put skipped bindings back.
    package func skippedCollectionBindings(
        _ bindings: Set<PackInstallPreview.Binding>, in collections: [RuleCollection],
        previous: InstalledPackRecord?
    ) -> [InstalledPackRecord.SkippedCollectionBinding]? {
        var skipped = previous?.skippedCollectionBindings ?? []
        for collection in collections where pack.managedCollectionIDs.contains(collection.id) {
            switch collection.configuration {
            case .list, .table:
                for (index, mapping) in collection.mappings.enumerated()
                    where bindings.contains(.mapping(collectionID: collection.id, input: mapping.input))
                {
                    skipped.append(.mapping(collectionID: collection.id, index: index, mapping: mapping))
                }
            case let .chordGroups(config):
                for chord in config.groups.flatMap(\.chords) where chord.isEnabled
                    && bindings.contains(.chord(collectionID: collection.id, chordID: chord.id))
                {
                    skipped.append(.chord(collectionID: collection.id, chordID: chord.id))
                }
            default:
                break
            }
        }
        return skipped.isEmpty ? nil : skipped
    }

    /// A pack's collection as Undo leaves it: on or off as before, with its current settings
    /// and the keys it gave up when it was turned on.
    package static func undoing(_ collection: RuleCollection, wasOn: Bool, record: InstalledPackRecord?) -> RuleCollection {
        var restored = [collection]
        restoreSkippedBindings(from: record, in: &restored)
        restored[0].isEnabled = wasOn
        return restored[0]
    }

    package static func restoreSkippedBindings(from record: InstalledPackRecord?, in collections: inout [RuleCollection]) {
        for binding in record?.skippedCollectionBindings ?? [] {
            switch binding {
            case let .mapping(collectionID, position, mapping):
                guard let index = collections.firstIndex(where: { $0.id == collectionID }),
                      !collections[index].mappings.contains(where: {
                          AdmissionEngine.bindingInput($0.input) == AdmissionEngine.bindingInput(mapping.input)
                      })
                else { continue }
                switch collections[index].configuration {
                case .list, .table:
                    collections[index].mappings.insert(mapping, at: max(0, min(position, collections[index].mappings.count)))
                default:
                    break
                }
            case let .chord(collectionID, chordID):
                guard let index = collections.firstIndex(where: { $0.id == collectionID }),
                      case var .chordGroups(config) = collections[index].configuration
                else { continue }
                for group in config.groups.indices {
                    if let chord = config.groups[group].chords.firstIndex(where: { $0.id == chordID }) {
                        config.groups[group].chords[chord].isEnabled = true
                    }
                }
                collections[index].configuration = .chordGroups(config)
            }
        }
    }

    package static func skipOptions(
        for verdict: AdmissionVerdict, incomingRules: [CustomRule], incomingCollections: [RuleCollection]
    ) -> [PackInstallPreview.SkipOption] {
        guard case let .conflict(key, layer, parties, _) = verdict.reason else { return [] }

        var options = incomingRules.filter { parties.contains(.customRule($0.id)) }.map { rule in
            PackInstallPreview.SkipOption(id: .rule(input: rule.input), label: rule.displayTitle)
        }
        for collection in incomingCollections where parties.contains(.collection(collection.id)) {
            if let activator = collection.momentaryActivator,
               activator.sourceLayer.displayName == layer,
               AdmissionEngine.bindingInput(activator.input) == key
            {
                return []
            }
            let countBefore = options.count
            switch collection.configuration {
            case .list, .table:
                for mapping in collection.mappings where AdmissionEngine.bindingInput(mapping.input) == key
                    && (key.contains(" ") || collection.targetLayer.displayName == layer)
                {
                    options.append(.init(id: .mapping(collectionID: collection.id, input: mapping.input),
                                         label: "\(mapping.input) → \(mapping.action.displayName)"))
                }
            case let .chordGroups(config):
                for chord in config.groups.flatMap(\.chords) where chord.isEnabled {
                    let keys = AdmissionEngine.chordInput(chord.keys)
                    if keys == key || (!key.contains(" ") && keys.split(separator: " ").contains(Substring(key))) {
                        let chordLabel = chord.keys.map { $0.uppercased() }.joined(separator: "+")
                        options.append(.init(id: .chord(collectionID: collection.id, chordID: chord.id),
                                             label: "\(chordLabel) → \(chord.action.displayName)"))
                    }
                }
            default:
                break
            }
            guard options.count > countBefore else { return [] }
        }
        return options
    }

    package static func needsSettingsChoice(_ managed: ManagedCollectionDefault, current: RuleCollection,
                                            catalogConfiguration: RuleCollectionConfiguration?) -> Bool
    {
        guard current.isEnabled, let recommended = managed.defaultConfiguration else { return false }
        return current.configuration != recommended && current.configuration != catalogConfiguration
    }

    /// The answer already given about this setting, unless it has changed since.
    package static func reviewedManagedSetting(
        _ decision: PackInstallPreview.ManagedSettingDecision?, for collection: RuleCollection
    ) -> Bool? {
        guard let decision, collection.isEnabled, collection.configuration == decision.previousConfiguration else { return nil }
        return decision.useRecommended
    }

    package static func turningOff(_ ids: Set<UUID>, in collections: [RuleCollection]) -> [RuleCollection] {
        collections.map { collection in
            var collection = collection
            if ids.contains(collection.id) { collection.isEnabled = false }
            return collection
        }
    }

    package static func turningOff(_ ids: Set<UUID>, in rules: [CustomRule]) -> [CustomRule] {
        rules.map { rule in
            var rule = rule
            if ids.contains(rule.id) { rule.isEnabled = false }
            return rule
        }
    }

    // MARK: - Giving settings back

    package struct PreviousSetting {
        let collectionID: UUID
        let configuration: RuleCollectionConfiguration
        let wasEnabled: Bool
    }

    /// The settings to give back, or nil when they belong to another pack. All of them must be
    /// readable, so that a damaged record never gives back only some.
    package func previousSettings(_ snapshot: PackCollectionSnapshot) throws -> [PreviousSetting]? {
        let ids = snapshot.entries.map(\.collectionID)
        guard snapshot.packID == pack.id, Set(ids).count == ids.count,
              Set(ids).isSubset(of: Set(pack.managedDefaults.map(\.collectionID)))
        else { return nil }
        let decoder = JSONDecoder()
        return try snapshot.entries.map { entry in
            try PreviousSetting(
                collectionID: entry.collectionID,
                configuration: decoder.decode(RuleCollectionConfiguration.self, from: entry.configurationJSON),
                wasEnabled: entry.wasEnabled
            )
        }
    }

    /// Whether someone has changed a setting this pack chose, so giving back the old one needs their say.
    package func wasChanged(since snapshot: PackCollectionSnapshot, in collections: [RuleCollection]) -> Bool {
        let saved = Set(snapshot.entries.map(\.collectionID))
        return pack.managedDefaults.contains { managed in
            guard saved.contains(managed.collectionID), let chosen = managed.defaultConfiguration,
                  let current = collections.first(where: { $0.id == managed.collectionID })
            else { return false }
            return current.configuration != chosen
        }
    }

    package static func differences(
        from collections: [RuleCollection], to previous: [PreviousSetting]
    ) -> [RuleCollectionConfiguration.SettingDiff] {
        previous.flatMap { setting in
            guard let current = collections.first(where: { $0.id == setting.collectionID }) else {
                return [RuleCollectionConfiguration.SettingDiff]()
            }
            return RuleCollectionConfiguration.diffSettings(current: current.configuration, proposed: setting.configuration)
        }
    }

    package static func restoring(_ previous: [PreviousSetting], in collections: [RuleCollection]) -> [RuleCollection] {
        var collections = collections
        for setting in previous {
            guard let index = collections.firstIndex(where: { $0.id == setting.collectionID }) else { continue }
            collections[index].configuration = setting.configuration
            collections[index].isEnabled = setting.wasEnabled
        }
        return collections
    }

    /// For when the settings given back conflict: the rules this pack replaced stay off.
    package func leavingReplacedRulesOff(in collections: [RuleCollection]) -> [RuleCollection] {
        Self.turningOff(Set(pack.managedDefaults.filter(\.disableOnInstall).map(\.collectionID)), in: collections)
    }
}
