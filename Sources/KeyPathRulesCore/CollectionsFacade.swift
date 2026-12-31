import Foundation
import KeyPathCore

public struct CollectionsFacade: Sendable {
    private let store: RuleCollectionStore
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit)?

    public init() {
        store = .shared
        admission = nil
    }

    package init(
        configDirectory: URL,
        gate: ConfigurationOperationGate,
        permit: ConfigurationOperationGate.Permit
    ) {
        store = RuleCollectionStore(fileURL: configDirectory.appendingPathComponent("RuleCollections.json"))
        admission = (gate, permit)
    }

    package init(store: RuleCollectionStore) {
        self.store = store
        admission = nil
    }

    /// A checked change to the saved collections. Only `edit` below can make one, and
    /// the store's `commit` accepts nothing else, so commands cannot save another way.
    struct CheckedEdit: Sendable {
        let collections: [RuleCollection]
        /// The file the change was made from, or nil if there was none.
        let original: Data?

        fileprivate init(collections: [RuleCollection], original: Data?) {
            self.collections = collections
            self.original = original
        }
    }

    /// Whether a command changed anything. Comparing the collections would not tell:
    /// loading adds missing defaults, which are saved only with a real change.
    private enum EditOutcome<Result: Sendable>: Sendable {
        case save(Result)
        case leave(Result)
    }

    /// Every method here that changes collections or layers goes through this: one permit,
    /// one read, one save. Turning a collection on or off is `PacksFacade.setCollection`. If `plan` throws, nothing is saved.
    private func edit<Result: Sendable>(
        _ plan: @Sendable (inout [RuleCollection]) async throws -> EditOutcome<Result>
    ) async throws -> Result {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            var (collections, original) = try await store.snapshotForEditing()
            switch try await plan(&collections) {
            case let .leave(result):
                return result
            case let .save(result):
                try await store.commit(CheckedEdit(collections: collections, original: original))
                return result
            }
        }
    }

    // MARK: - Collection CRUD

    public func loadRuleCollections() async -> [CLIRuleCollection] {
        await store.listCollections()
    }

    public func showCollection(nameOrId: String) async throws -> CLIRuleCollection? {
        try await store.showCollection(nameOrId: nameOrId)
    }

    public func showCollectionDetail(nameOrId: String) async throws -> CLIRuleCollectionDetail? {
        try await store.showCollectionDetail(nameOrId: nameOrId)
    }

    public func createCollection(name: String, category: String?, summary: String?) async throws -> CLIRuleCollection {
        try await edit { collections in
            let cat: RuleCollectionCategory = if let category {
                RuleCollectionCategory(rawValue: category) ?? .custom
            } else {
                .custom
            }
            let collection = RuleCollection(
                name: name,
                summary: summary ?? "",
                category: cat,
                mappings: []
            )
            collections.append(collection)
            return .save(CLIRuleCollection(from: collection))
        }
    }

    public func renameCollection(nameOrId: String, newName: String) async throws -> String? {
        try await edit { collections in
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return .leave(nil)
            }
            let oldName = collections[index].name
            collections[index].name = newName
            return .save(oldName)
        }
    }

    public func deleteCollection(nameOrId: String) async throws -> Bool {
        try await edit { collections in
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return .leave(false)
            }
            collections.remove(at: index)
            return .save(true)
        }
    }

    public func duplicateCollection(nameOrId: String, newName: String?) async throws -> CLIRuleCollection? {
        try await edit { collections in
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return .leave(nil)
            }
            let original = collections[index]
            // KeyPath finds these by ID, so a copy would not behave like the original.
            guard ![RuleCollectionIdentifier.neovimTerminal, RuleCollectionIdentifier.sequences, RuleCollectionIdentifier.chordGroups]
                .contains(original.id)
            else { throw CollectionNotCopyableError(name: original.name) }
            // Everything except its identity and its owner, or the copy lands on Base.
            let duplicate = RuleCollection(
                name: newName ?? "\(original.name) (Copy)",
                summary: original.summary,
                category: original.category,
                mappings: original.mappings,
                isEnabled: false,
                icon: original.icon,
                tags: original.tags,
                targetLayer: original.targetLayer,
                momentaryActivator: original.momentaryActivator,
                activationHint: original.activationHint,
                configuration: original.configuration,
                windowKeyConvention: original.windowKeyConvention,
                windowSnappingActivationMode: original.windowSnappingActivationMode,
                functionKeyMode: original.functionKeyMode
            )
            collections.insert(duplicate, at: index + 1)
            return .save(CLIRuleCollection(from: duplicate))
        }
    }

    public func reorderCollection(nameOrId: String, position: Int) async throws -> Bool {
        try await edit { collections in
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return .leave(false)
            }
            let collection = collections.remove(at: index)
            let targetIndex = min(max(0, position), collections.count)
            collections.insert(collection, at: targetIndex)
            return .save(true)
        }
    }

    // MARK: - Export / Import

    public func exportCollection(nameOrId: String) async throws -> CLIExportedCollection? {
        let collections = await store.loadCollections()
        guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
            return nil
        }
        return CLIExportedCollection(from: collections[index])
    }

    public func exportAllCollections() async -> [CLIExportedCollection] {
        let collections = await store.loadCollections()
        return collections.map { CLIExportedCollection(from: $0) }
    }

    public func importCollection(_ exported: CLIExportedCollection, onConflict: CLIConflictStrategy = .fail) async throws -> CLIRuleCollection {
        try await importCollections([exported], onConflict: onConflict)[0]
    }

    /// Imports every collection in one save. If one is refused, none are imported.
    public func importCollections(
        _ batch: [CLIExportedCollection], onConflict: CLIConflictStrategy = .fail
    ) async throws -> [CLIRuleCollection] {
        guard !batch.isEmpty else { return [] }
        return try await edit { collections in
            var results: [CLIRuleCollection] = []
            var changed = false
            for exported in batch {
                if let existingIndex = collections.firstIndex(where: { $0.name == exported.name }) {
                    switch onConflict {
                    case .fail:
                        throw AmbiguousCollectionMatch(
                            query: exported.name,
                            matches: [.init(name: collections[existingIndex].name, id: collections[existingIndex].id.uuidString)],
                            hint: "Use --on-conflict=replace to overwrite or --on-conflict=skip to no-op"
                        )
                    case .skip:
                        results.append(CLIRuleCollection(from: collections[existingIndex]))
                        continue
                    case .replace, .merge:
                        collections.remove(at: existingIndex)
                    }
                }
                let collection = exported.toRuleCollection()
                collections.append(collection)
                results.append(CLIRuleCollection(from: collection))
                changed = true
            }
            return changed ? .save(results) : .leave(results)
        }
    }

    // MARK: - Karabiner Import

    public func importFromKarabiner(data: Data, collectionName: String?, profileIndex: Int?) throws -> CLIKarabinerImportResult {
        let service = KarabinerConverterService()

        let result: KarabinerConversionResult
        do {
            result = try service.convert(data: data, profileIndex: profileIndex)
        } catch {
            if let complexResult = try? convertComplexModsFile(data: data, service: service) {
                result = complexResult
            } else {
                throw error
            }
        }

        let exportedCollections: [CLIExportedCollection]
        if let name = collectionName, !result.collections.isEmpty {
            let allMappings = result.collections.flatMap(\.mappings)
            let merged = RuleCollection(
                name: name,
                summary: "Imported from Karabiner profile: \(result.profileName)",
                category: .custom,
                mappings: allMappings
            )
            exportedCollections = [CLIExportedCollection(from: merged)]
        } else {
            exportedCollections = result.collections.map { CLIExportedCollection(from: $0) }
        }

        var warnings = result.warnings

        if !result.launcherMappings.isEmpty {
            warnings.append("\(result.launcherMappings.count) launcher mapping(s) found -- use the GUI to configure launcher shortcuts")
        }

        let skipped = result.skippedRules.map {
            CLISkippedRule(description: $0.description, reason: $0.reason)
        }

        return CLIKarabinerImportResult(
            profileName: result.profileName,
            collections: exportedCollections,
            appRules: result.appKeymaps.flatMap { keymap in
                keymap.overrides.map {
                    CLIImportedAppRule(
                        app: keymap.mapping.displayName, bundleIdentifier: keymap.mapping.bundleIdentifier,
                        input: $0.inputKey, output: $0.action.outputString
                    )
                }
            },
            skippedRules: skipped,
            warnings: warnings,
            appKeymaps: result.appKeymaps
        )
    }

    public func listKarabinerProfiles(data: Data) throws -> [CLIKarabinerProfile] {
        let service = KarabinerConverterService()
        let profiles = try service.getProfiles(from: data)
        return profiles.map {
            CLIKarabinerProfile(name: $0.name, index: $0.index, isSelected: $0.isSelected)
        }
    }

    private func convertComplexModsFile(data: Data, service: KarabinerConverterService) throws -> KarabinerConversionResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["rules"] != nil
        else {
            throw KarabinerImportError.invalidJSON("Not a recognized Karabiner format")
        }

        let title = json["title"] as? String ?? "Imported Rules"
        let wrapped: [String: Any] = [
            "profiles": [[
                "name": title,
                "selected": true,
                "complex_modifications": json,
            ]],
        ]

        let wrappedData = try JSONSerialization.data(withJSONObject: wrapped)
        return try service.convert(data: wrappedData, profileIndex: 0)
    }

    // MARK: - Layer CRUD

    public func listDefinedLayers() async -> [String] {
        let collections = await store.loadCollections()
        var layers = Set<String>()
        layers.insert("base")
        for collection in collections {
            layers.insert(collection.targetLayer.kanataName)
        }
        return layers.sorted()
    }

    public func createLayer(name: String) async throws -> CLIRuleCollection {
        try await edit { collections in
            let layer = Self.parseLayer(name)
            let collection = RuleCollection(
                name: "\(name) Layer",
                summary: "Rules for the \(name) layer",
                category: .layers,
                mappings: [],
                targetLayer: layer
            )
            collections.append(collection)
            return .save(CLIRuleCollection(from: collection))
        }
    }

    // MARK: - Helpers

    public func resolveCollectionIndex(nameOrId: String, in collections: [RuleCollection]) throws -> Int? {
        try RuleCollectionLookup.index(nameOrId: nameOrId, in: collections)
    }

    package static func parseLayer(_ name: String) -> RuleCollectionLayer {
        switch name.lowercased() {
        case "base": .base
        case "nav", "navigation": .navigation
        default: .custom(name)
        }
    }
}

public struct CollectionNotCopyableError: LocalizedError, Sendable {
    public let name: String
    public var errorDescription: String? {
        "'\(name)' can't be duplicated: KeyPath supports only one of it."
    }
}

public struct PackManagedCollectionError: Error, CustomStringConvertible {
    public let collectionName: String
    public let packName: String
    public let packID: String
    package init(collectionName: String, packName: String, packID: String) {
        self.collectionName = collectionName
        self.packName = packName
        self.packID = packID
    }

    public var description: String {
        let slug = packName.lowercased().replacingOccurrences(of: " ", with: "-")
        return "'\(collectionName)' is managed by pack '\(packName)'. Run 'keypath-cli pack uninstall \(slug)' to release it."
    }
}

// MARK: - Export/Import Types

public struct CLIExportedCollection: Codable, Sendable {
    public let name: String
    public let summary: String
    public let category: String
    public let isEnabled: Bool
    public let targetLayer: String
    public let configuration: RuleCollectionConfiguration?
    public let mappings: [CLIExportedMapping]

    public init(from collection: RuleCollection) {
        name = collection.name
        summary = collection.summary
        category = collection.category.rawValue
        isEnabled = collection.isEnabled
        targetLayer = collection.targetLayer.kanataName
        configuration = collection.configuration
        mappings = collection.mappings.map { CLIExportedMapping(from: $0) }
    }

    public func toRuleCollection() -> RuleCollection {
        let cat = RuleCollectionCategory(rawValue: category) ?? .custom
        let layer: RuleCollectionLayer = switch targetLayer {
        case "base": .base
        case "nav": .navigation
        default: .custom(targetLayer)
        }
        return RuleCollection(
            name: name,
            summary: summary,
            category: cat,
            mappings: mappings.map { $0.toKeyMapping() },
            isEnabled: isEnabled,
            targetLayer: layer,
            configuration: configuration ?? .list
        )
    }
}

public struct CLIExportedMapping: Codable, Sendable {
    public let input: String
    public let action: KeyAction
    public let shiftedOutput: String?
    public let behavior: MappingBehavior?

    public init(from mapping: KeyMapping) {
        input = mapping.input
        action = mapping.action
        shiftedOutput = mapping.shiftedOutput
        behavior = mapping.behavior
    }

    public func toKeyMapping() -> KeyMapping {
        KeyMapping(input: input, action: action, shiftedOutput: shiftedOutput, behavior: behavior)
    }
}

// MARK: - Karabiner Import Types

public struct CLIKarabinerImportResult: Codable, Sendable {
    public let profileName: String
    public let collections: [CLIExportedCollection]
    /// Shortcuts that apply in one app only.
    public let appRules: [CLIImportedAppRule]
    /// False for a preview, and when the import ran without `--apply`.
    public var appRulesImported = false
    public let skippedRules: [CLISkippedRule]
    public let warnings: [String]
    /// What `appRules` describes, in the form the app stores. Not part of the output.
    public var appKeymaps: [AppKeymap] = []

    private enum CodingKeys: String, CodingKey {
        case profileName, collections, appRules, appRulesImported, skippedRules, warnings
    }
}

public struct CLIImportedAppRule: Codable, Sendable {
    public let app: String
    public let bundleIdentifier: String
    public let input: String
    public let output: String
}

public struct CLISkippedRule: Codable, Sendable {
    public let description: String
    public let reason: String
}

public struct CLIKarabinerProfile: Codable, Sendable {
    public let name: String
    public let index: Int
    public let isSelected: Bool
}
