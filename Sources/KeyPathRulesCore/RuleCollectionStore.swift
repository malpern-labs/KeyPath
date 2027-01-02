import Foundation
import KeyPathCore

/// Lightweight persistence layer for rule collections.
/// Stores user-defined collections alongside the Kanata config inside the ~/.config/keypath directory.
package actor RuleCollectionStore {
    package static let shared = RuleCollectionStore()
    package static let currentSchemaVersion = 1

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    package nonisolated let fileURL: URL
    private let fileManager: FileManager
    private let catalog: RuleCollectionCatalog

    package struct LoadResult: Sendable {
        /// Collections the file had no readable entry for, so nobody chose whether they are on.
        package var notSaved: Set<UUID> = []
        package var collections: [RuleCollection]
        package var failedCollectionNames: [String]
        package var wasFullReset: Bool
        package var backupPath: String?
    }

    private struct VersionedCollections: Codable {
        var schemaVersion: Int
        var collections: [RuleCollection]
    }

    private struct PartialCollection: Decodable {
        var id: UUID?
        var name: String?

        private enum CodingKeys: String, CodingKey {
            case id, name
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try? container.decode(UUID.self, forKey: .id)
            name = try? container.decode(String.self, forKey: .name)
        }
    }

    private struct VersionedPartial: Decodable {
        var schemaVersion: Int?
        var collections: [FailableDecodable<RuleCollection>]
    }

    package init(
        fileURL: URL? = nil,
        fileManager: FileManager = Foundation.FileManager(),
        catalog: RuleCollectionCatalog = RuleCollectionCatalog()
    ) {
        self.fileManager = fileManager
        self.catalog = catalog
        // Under test, redirect to the per-process sandbox (AppPaths) so
        // concurrent test processes never race the same real
        // RuleCollections.json — the root cause of CLIPackCRUDTests
        // "could not enable associated rule collection" failures when multiple
        // runs overlap (parallel CI PRs, or multiple local Claude sessions).
        // InstalledPackTracker already isolates the same way; this closes the
        // gap. Production resolution is unchanged.
        let defaultDirectory = TestEnvironment.isRunningTests
            ? AppPaths.configDirectory
            : URL(fileURLWithPath: WizardSystemPaths.userConfigDirectory, isDirectory: true)
        self.fileURL = fileURL ?? defaultDirectory.appendingPathComponent("RuleCollections.json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        decoder = JSONDecoder()
    }

    /// Test-only compatibility alias for sandbox assertions.
    package var debugFileURL: URL {
        persistenceURL
    }

    /// The loads are internal. The app and the command line show rules through `SavedRules`, and load them to change
    /// them with the permit of the operation that saves the change: see `RulesToChange`.
    func loadCollections() -> [RuleCollection] {
        loadCollectionsDetailed().collections
    }

    func listCollections() -> [CLIRuleCollection] {
        loadCollections().map(CLIRuleCollection.init(from:))
    }

    package func showCollection(nameOrId: String) throws -> CLIRuleCollection? {
        let collections = loadCollections()
        guard let index = try RuleCollectionLookup.index(nameOrId: nameOrId, in: collections) else { return nil }
        return CLIRuleCollection(from: collections[index])
    }

    package func showCollectionDetail(nameOrId: String) throws -> CLIRuleCollectionDetail? {
        let collections = loadCollections()
        guard let index = try RuleCollectionLookup.index(nameOrId: nameOrId, in: collections) else { return nil }
        return CLIRuleCollectionDetail(from: collections[index])
    }

    /// Mutation owners need the persisted revision itself, without catalog
    /// defaults merged in. Falling back to defaults here could overwrite a
    /// configuration that was generated from an intentionally minimal source
    /// revision.
    func loadForMutation() throws -> [RuleCollection] {
        var data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return [] }
        data = HeldRules.split(data, hiding: catalog.hidden).shown
        if let versioned = try? decoder.decode(VersionedCollections.self, from: data) {
            return versioned.collections
        }
        return try decoder.decode([RuleCollection].self, from: data)
    }

    /// What `loadCollections()` returns, for a caller that will save it back.
    /// `loadCollections()` answers a file it cannot read or decode with the
    /// defaults, which is right for display and wrong before a save: saving
    /// that answer replaces the person's rules. This refuses instead, and
    /// leaves the file as it is.
    func loadCollectionsForEditing() throws -> [RuleCollection] {
        try snapshotForEditing().collections
    }

    /// The collections that are on, and those the file itself says are off. A built-in
    /// default says nothing about one the file lacks. Only reads; a damaged file gives none.
    func collectionsWithASavedState() -> [RuleCollection] {
        guard let (collections, data) = try? snapshotForEditing() else { return [] }
        let saved = data.flatMap { try? decodeEveryCollection(from: HeldRules.split($0, hiding: catalog.hidden).shown) } ?? []
        let savedIDs = Set(saved.map(\.id))
        return collections.filter { $0.isEnabled || savedIDs.contains($0.id) }
    }

    private func currentData() throws -> Data? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        do { return try Data(contentsOf: fileURL) }
        catch { throw RuleSourceUnreadableError(fileURL: fileURL, reason: error.localizedDescription) }
    }

    /// The collections to edit, and the exact file they came from.
    func snapshotForEditing() throws -> (collections: [RuleCollection], data: Data?) {
        guard let data = try currentData() else { return (catalog.defaultCollections(), nil) }
        do {
            return try (decodeAllCollections(from: HeldRules.split(data, hiding: catalog.hidden).shown), data)
        } catch {
            throw RuleSourceUnreadableError(fileURL: fileURL, reason: error.localizedDescription)
        }
    }

    /// Saves a change only if the file is still the one it was made from.
    func commit(_ edit: CollectionsFacade.CheckedEdit) throws {
        guard try currentData() == edit.original else { throw RulesChangedDuringEditError() }
        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encodedCollections(edit.collections).write(to: fileURL, options: .atomic)
    }

    func loadCollectionsDetailed() -> LoadResult {
        var saved: Set<UUID> = []
        var result = loadCollections(readingIDsInto: &saved)
        result.notSaved = Set(result.collections.map(\.id)).subtracting(saved)
        return result
    }

    private func loadCollections(readingIDsInto saved: inout Set<UUID>) -> LoadResult {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return LoadResult(collections: catalog.defaultCollections(), failedCollectionNames: [], wasFullReset: false)
        }

        let data: Data
        do {
            data = try HeldRules.split(Data(contentsOf: fileURL), hiding: catalog.hidden).shown
        } catch {
            AppLogger.shared.log(
                "⚠️ [RuleCollectionStore] Failed to read file: \(error). Falling back to defaults."
            )
            return LoadResult(collections: catalog.defaultCollections(), failedCollectionNames: [], wasFullReset: true)
        }

        // Fast path: try atomic decode of all collections
        if let decoded = try? decodeEveryCollection(from: data) {
            saved = Set(decoded.map(\.id))
            let result = asLoaded(decoded)
            return LoadResult(collections: result, failedCollectionNames: [], wasFullReset: false)
        }

        // Slow path: per-collection resilient decode
        AppLogger.shared.log("⚠️ [RuleCollectionStore] Atomic decode failed, trying per-collection recovery...")
        let backupPath = backupBeforeFallback()
        var result = decodeCollectionsResiliently(from: data, saved: &saved)
        result.backupPath = backupPath
        return result
    }

    private func decodeAllCollections(from data: Data) throws -> [RuleCollection] {
        try asLoaded(decodeEveryCollection(from: data))
    }

    private func decodeEveryCollection(from data: Data) throws -> [RuleCollection] {
        if let versioned = try? decoder.decode(VersionedCollections.self, from: data) { return versioned.collections }
        return try decoder.decode([RuleCollection].self, from: data)
    }

    private func decodeCollectionsResiliently(from data: Data, saved: inout Set<UUID>) -> LoadResult {
        var recovered: [RuleCollection] = []
        var failedNames: [String] = []

        // Try versioned wrapper with per-element failable decode
        let elements: [FailableDecodable<RuleCollection>]
        if let versioned = try? decoder.decode(VersionedPartial.self, from: data) {
            elements = versioned.collections
        } else if let plain = try? decoder.decode([FailableDecodable<RuleCollection>].self, from: data) {
            elements = plain
        } else {
            // JSON structure itself is broken — try to extract names for reporting
            let partialNames = extractPartialNames(from: data)
            AppLogger.shared.log(
                "⚠️ [RuleCollectionStore] JSON structure unreadable. Full reset to defaults."
            )
            return LoadResult(
                collections: catalog.defaultCollections(),
                failedCollectionNames: partialNames,
                wasFullReset: true
            )
        }

        // Pair each failable result with a partial decode for the name
        let partials = (try? decoder.decode(VersionedPartialNames.self, from: data))?.collections
            ?? (try? decoder.decode([PartialCollection].self, from: data))
            ?? []

        for (index, element) in elements.enumerated() {
            if let collection = element.value {
                recovered.append(collection)
            } else {
                let name = (index < partials.count ? partials[index].name : nil) ?? String(localized: "Unknown (#\(index + 1))")
                failedNames.append(name)
                AppLogger.shared.log(
                    "⚠️ [RuleCollectionStore] Failed to decode collection '\(name)' — using catalog default"
                )
            }
        }

        saved = Set(recovered.map(\.id))
        let upgraded = asLoaded(recovered)
        return LoadResult(collections: upgraded, failedCollectionNames: failedNames, wasFullReset: false)
    }

    private func extractPartialNames(from data: Data) -> [String] {
        if let versioned = try? decoder.decode(VersionedPartialNames.self, from: data) {
            return versioned.collections.compactMap(\.name)
        }
        if let partials = try? decoder.decode([PartialCollection].self, from: data) {
            return partials.compactMap(\.name)
        }
        return []
    }

    /// What these collections are once saved and loaded again. A check before a save asks this too.
    func asLoaded(_ collections: [RuleCollection]) -> [RuleCollection] {
        // Additive menu choices are safe to expose on read. Changes to the
        // underlying rule still go through the backed-up review flow.
        var upgraded = collections
            .filter { $0.id != RuleCollectionIdentifier.typingSounds }
            .map(catalog.addingAvailablePresets)

        // An existing profile is missing an entry because the catalog gained one or
        // its entry failed to decode. Anything that arrives this way stays off until
        // the user enables it, except macOS Function Keys, which every generated
        // profile needs. That one comes from the fresh-profile default (plain
        // F1–F12), not the catalog's media definition: the driverless session
        // cannot send consumer keys, so media mode would make the whole profile
        // refuse to run.
        let fresh = catalog.defaultCollections()
        for collection in catalog.originalCollections() where !upgraded.contains(where: { $0.id == collection.id }) {
            if collection.id == RuleCollectionIdentifier.macFunctionKeys,
               let functionKeys = fresh.first(where: { $0.id == collection.id })
            {
                upgraded.append(functionKeys)
                continue
            }
            var filled = collection
            filled.isEnabled = false
            upgraded.append(filled)
        }
        return upgraded
    }

    /// Make a restorable copy before a user-approved catalog update. This is a
    /// separate, explicit backup from corruption recovery: it records a choice,
    /// not a failed decode.
    package func backupForCatalogUpdate() throws -> String? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let backupDir = fileURL.deletingLastPathComponent().appendingPathComponent(".backups")
        try fileManager.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let backupURL = backupDir.appendingPathComponent("RuleCollections-catalog-update-\(timestamp).json")
        try fileManager.copyItem(at: fileURL, to: backupURL)
        AppLogger.shared.log("📦 [RuleCollectionStore] Backed up collections before catalog update: \(backupURL.lastPathComponent)")
        return backupURL.path
    }

    @discardableResult
    private func backupBeforeFallback() -> String? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let backupDir = fileURL.deletingLastPathComponent().appendingPathComponent(".backups")
        try? fileManager.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let backupURL = backupDir.appendingPathComponent("RuleCollections-\(timestamp).json")

        do {
            try fileManager.copyItem(at: fileURL, to: backupURL)
            AppLogger.shared.log("📦 [RuleCollectionStore] Backed up config to \(backupURL.lastPathComponent)")
            return backupURL.path
        } catch {
            AppLogger.shared.log("⚠️ [RuleCollectionStore] Failed to backup: \(error)")
            return nil
        }
    }

    /// A saved rule that this build leaves out stays in the file, for a build that has it.
    package func encodedCollections(_ collections: [RuleCollection]) throws -> Data {
        let encoded = try encoder.encode(VersionedCollections(schemaVersion: Self.currentSchemaVersion, collections: collections))
        guard !catalog.hidden.isEmpty, fileManager.fileExists(atPath: fileURL.path) else { return encoded }
        return try HeldRules.adding(HeldRules.split(Data(contentsOf: fileURL), hiding: catalog.hidden).held, to: encoded)
    }

    package var persistenceURL: URL {
        fileURL
    }

    // MARK: - Helper Types

    private struct VersionedPartialNames: Decodable {
        var collections: [PartialCollection]
    }
}

/// Wraps a Decodable type so that individual elements in an array can fail without
/// breaking the entire array decode.
struct FailableDecodable<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try? container.decode(T.self)
    }
}

#if DEBUG
    package extension RuleCollectionStore {
        /// Convenience initializer used by tests so they can provide a sandboxed location.
        nonisolated static func testStore(at url: URL) -> RuleCollectionStore {
            RuleCollectionStore(fileURL: url)
        }
    }
#endif

/// A rules file exists and could not be read in full, so nothing was saved over it.
public struct RuleSourceUnreadableError: Error, CustomStringConvertible, LocalizedError {
    public let fileURL: URL
    public let reason: String

    package init(fileURL: URL, reason: String) {
        self.fileURL = fileURL
        self.reason = reason
    }

    public var description: String {
        "Nothing was changed: KeyPath could not read your rules at \(fileURL.path) (\(reason)). "
            + "Fix or restore that file, or run 'keypath-cli config restore' with a backup, then try again."
    }

    public var errorDescription: String? {
        description
    }
}
