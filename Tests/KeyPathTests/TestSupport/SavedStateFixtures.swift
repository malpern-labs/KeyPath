import Foundation
@testable import KeyPathRulesCore

/// Puts a saved state in place for a test. The app has no such shortcut: it saves through
/// `ConfigurationService`, which writes the generated files and takes its turn.
extension AppKeymapStore {
    func saveKeymaps(_ keymaps: [AppKeymap]) throws {
        try FileManager.default.createDirectory(
            at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try encodedKeymaps(keymaps).write(to: persistenceURL, options: .atomic)
        publishCommittedKeymaps(keymaps)
    }

    func upsertKeymap(_ keymap: AppKeymap) throws {
        var keymaps = loadKeymaps()
        Self.upsert(keymap, in: &keymaps)
        try saveKeymaps(keymaps)
    }

    func removeKeymap(bundleIdentifier: String) throws {
        try saveKeymaps(loadKeymaps().filter { $0.mapping.bundleIdentifier != bundleIdentifier })
    }
}

extension InstalledPackTracker {
    func upsert(_ record: InstalledPackRecord) async throws {
        try await saveRecordChange(.init(tracker: self, record: record))
    }

    func remove(packID: String) async throws {
        try await saveRecordChange(.init(tracker: self, removing: packID))
    }
}
