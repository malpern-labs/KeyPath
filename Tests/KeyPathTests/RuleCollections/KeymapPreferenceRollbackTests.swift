import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class KeymapPreferenceRollbackTests: KeyPathTestCase {
    func testFailedChangePreservesPunctuationPreferencesAndExactPreviousCollection() async throws {
        for previouslyStored in [true, false] {
            try await withManager(blockWrites: true) { manager, preferences in
                let oldID = LogicalKeymap.dvorak.id
                manager.activeKeymapId = oldID
                manager.keymapIncludesPunctuation = false
                var previous = try XCTUnwrap(KeymapMappingGenerator.generateCollection(for: oldID, includePunctuation: false))
                previous.name = "Customized Dvorak"
                manager.ruleCollections = [previous]
                if previouslyStored {
                    KeymapPreferences.testSave(oldID, includePunctuation: false, to: preferences)
                }
                var reloadCount = 0
                manager.onRulesChanged = {
                    reloadCount += 1
                    return ReloadResult(success: true, response: nil, errorMessage: nil)
                }
                _ = await manager.setActiveKeymap(LogicalKeymap.colemak.id, includePunctuation: true)
                XCTAssertEqual(manager.activeKeymapId, oldID)
                XCTAssertFalse(manager.keymapIncludesPunctuation)
                XCTAssertEqual(manager.ruleCollections.map(\.id), [previous.id])
                XCTAssertEqual(manager.ruleCollections.first?.name, previous.name)
                XCTAssertEqual(manager.ruleCollections.first?.mappings, previous.mappings)
                XCTAssertEqual(reloadCount, 0)
                XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), previouslyStored ? oldID : LogicalKeymap.defaultId)
                XCTAssertFalse(KeymapPreferences.includePunctuation(for: LogicalKeymap.colemak.id, userDefaults: preferences))
            }
        }
    }

    func testPendingSavePersistsTheSelectedKeymapAndPunctuation() async throws {
        try await withManager(blockWrites: false) { manager, preferences in
            manager.onRulesChanged = {
                ReloadResult(success: false, response: nil, errorMessage: "offline", disposition: .pending)
            }
            _ = await manager.setActiveKeymap(LogicalKeymap.dvorak.id, includePunctuation: true)
            XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.dvorak.id)
            XCTAssertTrue(KeymapPreferences.includePunctuation(for: LogicalKeymap.dvorak.id, userDefaults: preferences))
            let stored = await manager.ruleCollectionStore.loadCollections()
            XCTAssertTrue(stored.contains { $0.id == RuleCollectionIdentifier.keymapLayout })
            manager.activeKeymapId = LogicalKeymap.qwertyUSId
            manager.keymapIncludesPunctuation = false
            manager.restoreKeymapState()
            XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.dvorak.id)
            XCTAssertTrue(manager.keymapIncludesPunctuation)
        }
    }

    func testRejectedReloadRestoresExactFilesAndPreferencesBeforeFeedback() async throws {
        try await withManager(blockWrites: false) { manager, preferences in
            _ = await manager.setActiveKeymap(LogicalKeymap.dvorak.id, includePunctuation: false)
            let originalCollections = manager.ruleCollections
            let before = try await self.files(manager)
            var reloads = 0
            var errors = 0
            manager.onRulesChanged = {
                reloads += 1
                if reloads == 2 {
                    do { let restored = try await self.files(manager); XCTAssertEqual(restored, before) }
                    catch { XCTFail("\(error)") }
                }
                return Self.reload(reloads == 1 ? .rejected : .applied)
            }
            manager.onError = { _ in
                errors += 1
                XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.dvorak.id)
                XCTAssertFalse(manager.keymapIncludesPunctuation)
                XCTAssertEqual(manager.ruleCollections, originalCollections)
                XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.dvorak.id, "nothing to put back")
            }
            _ = await manager.setActiveKeymap(LogicalKeymap.colemak.id, includePunctuation: true)
            XCTAssertEqual(reloads, 2)
            XCTAssertEqual(errors, 1)
            let after = try await self.files(manager)
            XCTAssertEqual(after, before)
            XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.dvorak.id)
        }
    }

    func testExternalConfigDuringFailedKeymapSaveIsPreserved() async throws {
        try await withManager(blockWrites: false) { manager, _ in
            _ = await manager.setActiveKeymap(LogicalKeymap.dvorak.id, includePunctuation: false)
            let url = URL(fileURLWithPath: manager.configurationService.configurationPath)
            let external = ";; external editor revision"
            var reloads = 0
            var message: String?
            manager.onError = { message = $0 }
            manager.onRulesChanged = {
                reloads += 1
                do { try external.write(to: url, atomically: true, encoding: .utf8) }
                catch { XCTFail("\(error)") }
                return Self.reload(.rejected)
            }
            _ = await manager.setActiveKeymap(LogicalKeymap.colemak.id, includePunctuation: true)
            XCTAssertEqual(reloads, 1)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), external)
            XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.dvorak.id)
            XCTAssertTrue(message?.contains("Recovery needs attention") == true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(url.deletingLastPathComponent()).path))
        }
    }

    func testInterruptedStateRecoversBeforeKeymapSnapshot() async throws {
        try await withManager(blockWrites: false) { manager, _ in
            manager.ruleCollections = RuleCollectionCatalog().defaultCollections().map { collection in
                var disabled = collection
                disabled.isEnabled = false
                return disabled
            }
            manager.customRules = [CustomRule(input: "f20", action: .keystroke(key: "f19"), createdAt: Date(timeIntervalSince1970: 42))]
            _ = await manager.setActiveKeymap(LogicalKeymap.dvorak.id, includePunctuation: false)
            let originalRules = manager.customRules
            let before = try await self.files(manager)
            let service = manager.configurationService
            try await service.operationGate.withOperation { @MainActor permit in
                _ = try await service.stageRuleState(ruleCollections: [], customRules: [], collectionStore: manager.ruleCollectionStore,
                                                     customStore: manager.customRulesStore, mutationPermit: permit)
            }
            manager.customRules = []
            var reloads = 0
            manager.onRulesChanged = {
                reloads += 1
                if reloads != 2 {
                    do { let restored = try await self.files(manager); XCTAssertEqual(restored, before) }
                    catch { XCTFail("\(error)") }
                }
                return Self.reload(reloads == 2 ? .rejected : .applied)
            }
            _ = await manager.setActiveKeymap(LogicalKeymap.colemak.id, includePunctuation: true)
            XCTAssertEqual(reloads, 3, "Recover old operation, reject new edit, then recover the old layout")
            XCTAssertEqual(manager.customRules, originalRules)
            XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.dvorak.id)
            let after = try await self.files(manager)
            XCTAssertEqual(after, before)
        }
    }

    /// The labels read this value, so it must not change until the keys do.
    func testTheSavedLayoutChangesOnlyOnceTheKeysHave() async throws {
        try await withManager(blockWrites: false) { manager, preferences in
            manager.onRulesChanged = {
                XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.defaultId)
                return Self.reload(.applied)
            }
            _ = await manager.setActiveKeymap(LogicalKeymap.colemak.id, includePunctuation: false)
            XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.colemak.id)
        }
    }

    func testTheLayoutInUseInAnOlderVersionIsKeptAndItsCopyRemoved() async throws {
        try await withManager(blockWrites: false) { manager, preferences in
            preferences.set(LogicalKeymap.colemak.id, forKey: "overlayKeymapId")
            preferences.set(LogicalKeymap.dvorak.id, forKey: "activeKeymapId")
            preferences.set(true, forKey: "keymapIncludesPunctuation")
            manager.restoreKeymapState()
            XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.dvorak.id)
            XCTAssertTrue(manager.keymapIncludesPunctuation)
            XCTAssertEqual(KeymapPreferences.savedLayout(in: preferences), LogicalKeymap.dvorak.id)
            XCTAssertNil(preferences.object(forKey: "overlayKeymapId"))
        }
    }

    /// 1.8.0 could be closed after the picker had changed and before the keys had.
    func testAPickersCopyAloneIsNotTheLayoutInUse() async throws {
        try await withManager(blockWrites: false) { manager, preferences in
            preferences.set(LogicalKeymap.colemak.id, forKey: "overlayKeymapId")
            manager.restoreKeymapState()
            XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.defaultId)
        }
    }

    private static func reload(_ disposition: ReloadDisposition) -> ReloadResult {
        ReloadResult(success: disposition == .applied, response: nil, errorMessage: "injected \(disposition)", disposition: disposition)
    }

    private func files(_ manager: RuleCollectionsManager) async throws -> [String: Data] {
        let paths = await ["config": URL(fileURLWithPath: manager.configurationService.configurationPath),
                           "collections": manager.ruleCollectionStore.persistenceURL,
                           "customRules": manager.customRulesStore.persistenceURL]
        return try paths.mapValues { try Data(contentsOf: $0) }
    }

    private func withManager(blockWrites: Bool, test: @MainActor (RuleCollectionsManager, UserDefaults) async throws -> Void) async throws {
        let suite = "KeymapRollbackTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configDirectory = directory.appendingPathComponent("config")
        if blockWrites { try "blocked".write(to: configDirectory, atomically: true, encoding: .utf8) }
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService(configDirectory: configDirectory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service, keymapPreferences: preferences)
        try await test(manager, preferences)
    }
}
