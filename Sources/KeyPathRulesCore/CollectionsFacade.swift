import Foundation
import KeyPathCore

public struct CollectionsFacade: Sendable {
    private var service: ConfigurationService?
    private let store: RuleCollectionStore
    private let admission: (gate: ConfigurationOperationGate, permit: ConfigurationOperationGate.Permit)?
    private var preferences: RecoverableRuleWrite.PreferenceDefaults?
    private let installedPackTracker: InstalledPackTracker?

    public init() {
        store = .shared
        installedPackTracker = .shared
        admission = nil
    }

    package init(
        configDirectory: URL,
        gate: ConfigurationOperationGate,
        permit: ConfigurationOperationGate.Permit, service: ConfigurationService? = nil,
        installedPackTracker: InstalledPackTracker, preferences: RecoverableRuleWrite.PreferenceDefaults? = nil
    ) {
        self.service = service
        self.preferences = preferences
        store = RuleCollectionStore(fileURL: configDirectory.appendingPathComponent("RuleCollections.json"))
        admission = (gate, permit)
        self.installedPackTracker = installedPackTracker
    }

    package init(store: RuleCollectionStore, installedPackTracker: InstalledPackTracker? = nil) {
        self.store = store
        self.installedPackTracker = installedPackTracker
        admission = nil
    }

    private func withMutation<Result: Sendable>(
        _ body: @Sendable ([RuleCollection], RuleBook.Revision.CollectionWrite) async throws -> Result
    ) async throws -> Result {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let gate = admission?.gate ?? ConfigurationOperationGate(configurationDirectory: directory)
        return try await gate.withOperation(using: admission?.permit) { _ in
            try RulesFacade.requireCommittedRules(in: directory)
            let revision = try RuleBook.Revision(directory: directory, preferences: preferences ?? .init(RecoverableRuleWrite.PreferenceDefaults.canonical))
            let collections = try await store.loadCollectionsForEditing()
            let proof = try await revision.collectionWrite(for: collections)
            return try await body(collections, proof)
        }
    }

    private func requireUnmanaged(_ collection: RuleCollection) async throws {
        let directory = await store.persistenceURL.deletingLastPathComponent()
        let tracker = installedPackTracker ?? InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        if let id = try await tracker.ownerForMutation(collection.id) {
            throw PackManagedCollectionError(collectionName: collection.name, packName: PackRegistry.pack(id: id)?.name ?? id, packID: id)
        }
    }

    // MARK: - Collection CRUD

    public func loadRuleCollections() async -> [CLIRuleCollection] {
        await store.listCollections()
    }

    public func enableCollection(nameOrId: String) async throws -> String? {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return nil
            }
            try await requireUnmanaged(collections[index])
            collections[index].isEnabled = true
            try await store.saveCollections(collections, preserving: proof)
            return collections[index].name
        }
    }

    public func disableCollection(nameOrId: String) async throws -> String? {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return nil
            }
            try await requireUnmanaged(collections[index])
            collections[index].isEnabled = false
            try await store.saveCollections(collections, preserving: proof)
            return collections[index].name
        }
    }

    public func showCollection(nameOrId: String) async throws -> CLIRuleCollection? {
        try await store.showCollection(nameOrId: nameOrId)
    }

    public func showCollectionDetail(nameOrId: String) async throws -> CLIRuleCollectionDetail? {
        try await store.showCollectionDetail(nameOrId: nameOrId)
    }

    public func createCollection(name: String, category: String?, summary: String?) async throws -> CLIRuleCollection {
        try await withMutation { original, proof in
            var collections = original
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
            try await store.saveCollections(collections, preserving: proof)
            return CLIRuleCollection(from: collection)
        }
    }

    public func renameCollection(nameOrId: String, newName: String) async throws -> String? {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return nil
            }
            try await requireUnmanaged(collections[index])
            let oldName = collections[index].name
            collections[index].name = newName
            try await store.saveCollections(collections, preserving: proof)
            return oldName
        }
    }

    public func deleteCollection(nameOrId: String) async throws -> Bool {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return false
            }
            try await requireUnmanaged(collections[index])
            collections.remove(at: index)
            try await store.saveCollections(collections, preserving: proof)
            return true
        }
    }

    public func duplicateCollection(nameOrId: String, newName: String?) async throws -> CLIRuleCollection? {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return nil
            }
            var duplicate = collections[index]
            duplicate = RuleCollection(
                name: newName ?? "\(duplicate.name) (Copy)",
                summary: duplicate.summary,
                category: duplicate.category,
                mappings: duplicate.mappings,
                isEnabled: false
            )
            collections.insert(duplicate, at: index + 1)
            try await store.saveCollections(collections, preserving: proof)
            return CLIRuleCollection(from: duplicate)
        }
    }

    public func reorderCollection(nameOrId: String, position: Int) async throws -> Bool {
        try await withMutation { original, proof in
            var collections = original
            guard let index = try resolveCollectionIndex(nameOrId: nameOrId, in: collections) else {
                return false
            }
            let collection = collections.remove(at: index)
            let targetIndex = min(max(0, position), collections.count)
            collections.insert(collection, at: targetIndex)
            try await store.saveCollections(collections, preserving: proof)
            return true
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

    public func importCollection(_ exported: CLIExportedCollection, onConflict: CLIConflictStrategy = .fail, dryRun: Bool = false) async throws -> CLIRuleCollection {
        let results = try await importCollections([exported], onConflict: onConflict, dryRun: dryRun)
        guard let result = results.first else { throw EnsureValidationError(message: "Missing collection import result.") }
        return result
    }

    /// All rows share one candidate and one publication, even for a converted profile.
    package func importCollections(_ batch: [CLIExportedCollection], onConflict: CLIConflictStrategy, dryRun: Bool, incomingApps: [AppKeymap] = []) async throws -> [CLIRuleCollection] {
        try await withMutation { original, proof in
            var collections = original
            // A Karabiner import may already have committed the app portion.
            // Never replace that proof with a fresh snapshot of an intervening edit.
            try await service?.requireValidatedSources()
            try proof.revision.requireCurrent()
            var results: [CLIRuleCollection] = []
            for exported in batch {
                var replacement: RuleCollection?
                if let index = try RuleCollectionLookup.exactName(exported.name, in: collections) {
                    switch onConflict {
                    case .fail:
                        throw AmbiguousCollectionMatch(
                            query: exported.name,
                            matches: [.init(name: collections[index].name, id: collections[index].id.uuidString)],
                            hint: "Use --on-conflict=replace to overwrite or --on-conflict=skip to no-op"
                        )
                    case .skip:
                        results.append(CLIRuleCollection(from: collections[index], skipped: true))
                        continue
                    case .replace, .merge:
                        try await requireUnmanaged(collections[index])
                        replacement = collections[index]
                        collections.remove(at: index)
                        results.removeAll { $0.name.caseInsensitiveCompare(exported.name) == .orderedSame }
                    }
                }
                for mapping in exported.mappings {
                    _ = try RuleBook.checkedBehavior(mapping.behavior)
                    if case let .keystroke(raw) = mapping.action, CLIExportedMapping.importedOutput(raw) == nil {
                        throw EnsureValidationError(message: "Invalid keystroke in collection \(exported.name): \(raw)")
                    }
                }
                let collection = try exported.replacing(replacement)
                var slots = Set<String>()
                for mapping in collection.mappings {
                    try RuleBook.validateInput(mapping.input)
                    guard slots.insert(AdmissionEngine.bindingInput(mapping.input)).inserted else {
                        throw EnsureValidationError(message: "Duplicate input in collection \(collection.name): \(mapping.input)")
                    }
                    try RuleBook.validateOutput(mapping)
                }
                collections.append(collection)
                results.append(CLIRuleCollection(from: collection))
            }
            let changed = results.contains { $0.skipped != true }
            if changed || !incomingApps.isEmpty {
                try await store.previewCollections(collections, preserving: proof, incomingApps: incomingApps)
            }
            if !dryRun {
                let committed = changed ? try await store.saveCollections(collections, preserving: proof) : proof.revision
                await service?.didCommitCLIRules(committed)
            }
            return results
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
        try await withMutation { original, proof in
            var collections = original
            let layer = Self.parseLayer(name)
            let collection = RuleCollection(
                name: "\(name) Layer",
                summary: "Rules for the \(name) layer",
                category: .layers,
                mappings: [],
                targetLayer: layer
            )
            collections.append(collection)
            try await store.saveCollections(collections, preserving: proof)
            return CLIRuleCollection(from: collection)
        }
    }

    public func deleteLayer(name: String) async throws -> Int {
        try await withMutation { original, proof in
            var collections = original
            let targetName = Self.parseLayer(name).kanataName
            let before = collections.count
            for row in collections where row.targetLayer.kanataName == targetName {
                try await requireUnmanaged(row)
            }
            collections.removeAll { $0.targetLayer.kanataName == targetName }
            let removed = before - collections.count
            if removed > 0 {
                try await store.saveCollections(collections, preserving: proof)
            }
            return removed
        }
    }

    public func renameLayer(oldName: String, newName: String) async throws -> Int {
        try await withMutation { original, proof in
            var collections = original
            let oldLayerName = Self.parseLayer(oldName).kanataName
            let newLayer = Self.parseLayer(newName)
            var updated = 0
            for i in collections.indices {
                if collections[i].targetLayer.kanataName == oldLayerName {
                    try await requireUnmanaged(collections[i])
                    collections[i].targetLayer = newLayer
                    updated += 1
                }
            }
            if updated > 0 {
                try await store.saveCollections(collections, preserving: proof)
            }
            return updated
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

    /// The portable format omits activators, per-device outputs and other
    /// catalog behavior. Preserve the complete original on a round trip.
    /// Never assign special catalog behavior to unrelated imported mappings.
    fileprivate func replacing(_ previous: RuleCollection?) throws -> RuleCollection {
        guard var existing = previous else { return toRuleCollection() }
        let original = CLIExportedCollection(from: existing)
        /// The first replacement may already have canonicalized a named key.
        func portable(_ mapping: CLIExportedMapping) -> CLIExportedMapping {
            CLIExportedMapping(from: mapping.toKeyMapping())
        }
        if original.mappings.map(portable) == mappings.map(portable), original.category == category, original.targetLayer == targetLayer, original.configuration == configuration {
            existing.mappings = zip(mappings, existing.mappings).map { $0.toKeyMapping(preserving: $1) }
            existing.summary = summary
            existing.isEnabled = isEnabled
            return existing
        }
        guard !existing.isSystemDefault, existing.owningPackID == nil, existing.momentaryActivator == nil,
              !RuleCollectionCatalog().defaultCollections().contains(where: { $0.id == existing.id })
        else {
            throw EnsureValidationError(message: "This collection has built-in behavior. Use a different name to import different mappings.")
        }
        return toRuleCollection(id: existing.id)
    }

    public func toRuleCollection() -> RuleCollection {
        toRuleCollection(id: UUID())
    }

    fileprivate func toRuleCollection(id: UUID) -> RuleCollection {
        let cat = RuleCollectionCategory(rawValue: category) ?? .custom
        let layer: RuleCollectionLayer = switch targetLayer {
        case "base": .base
        case "nav": .navigation
        default: .custom(targetLayer)
        }
        return RuleCollection(
            id: id, name: name,
            summary: summary,
            category: cat,
            mappings: mappings.map { $0.toKeyMapping() },
            isEnabled: isEnabled,
            targetLayer: layer,
            configuration: configuration ?? .list
        )
    }
}

public struct CLIExportedMapping: Codable, Sendable, Equatable {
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

    /// Legacy exports use keystroke for both named outputs and typed text.
    /// Keep digit strings without treating an unknown key name as literal text.
    fileprivate static func importedOutput(_ raw: String) -> String? {
        if let key = RuleBook.collectionOutput(raw) { return key }
        guard raw.count > 1, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              KanataKeyConverter.convertToKanataSequence(raw) == "(macro " + raw.map(String.init).joined(separator: " ") + ")" else { return nil }
        return raw
    }

    public func toKeyMapping() -> KeyMapping {
        toKeyMapping(preserving: nil)
    }

    fileprivate func toKeyMapping(preserving previous: KeyMapping?) -> KeyMapping {
        let output: KeyAction = if case let .keystroke(raw) = action, let canonical = CLIExportedMapping.importedOutput(raw) {
            .keystroke(key: canonical)
        } else { action }
        return KeyMapping(id: previous?.id ?? UUID(), input: RuleBook.singleKey(input) ?? input, action: output,
                          shiftedOutput: shiftedOutput.map { RuleBook.outputKey($0) ?? $0 },
                          ctrlOutput: previous?.ctrlOutput, description: previous?.description,
                          sectionBreak: previous?.sectionBreak ?? false, sectionLabel: previous?.sectionLabel,
                          behavior: (try? RuleBook.checkedBehavior(behavior)) ?? behavior,
                          deviceOverrides: previous?.deviceOverrides)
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
    public var skippedCollections: [String]?
    public let skippedRules: [CLISkippedRule]
    public let warnings: [String]
    /// What `appRules` describes, in the form the app stores. Not part of the output.
    public var appKeymaps: [AppKeymap] = []

    private enum CodingKeys: String, CodingKey {
        case profileName, collections, appRules, appRulesImported, skippedRules, warnings, skippedCollections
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
