import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Reset is the way out of a broken setup, so it must work from any state and
/// leave the configuration, rules and pack records agreeing with each other.
@MainActor
final class ResetToDefaultsTests: KeyPathTestCase {
    private var directory: URL!
    private var manager: RuleCollectionsManager!
    private var tracker: InstalledPackTracker!
    private var keymapDefaults: UserDefaults!
    private var keymapSuite = ""

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        keymapSuite = "ResetToDefaultsTests.\(UUID().uuidString)"
        keymapDefaults = try XCTUnwrap(UserDefaults(suiteName: keymapSuite))
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules,
            configurationService: .sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules),
            keymapPreferences: keymapDefaults, installedPackTracker: tracker
        )
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections()
        manager.customRules = [CustomRule(input: "f20", action: .keystroke(key: "f19"))]
        try await manager.configurationService.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: manager.customRules,
            collectionStore: collections, customStore: rules
        )
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        keymapDefaults?.removePersistentDomain(forName: keymapSuite)
        manager = nil
        tracker = nil
        directory = nil
        try await super.tearDown()
    }

    private func file(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    private func assertReset(_ context: String) async throws {
        let collections = try await manager.ruleCollectionStore.loadForMutation()
        let rules = try await manager.customRulesStore.loadForMutation()
        let functionKeys = [RuleCollectionIdentifier.macFunctionKeys]
        XCTAssertEqual(collections.filter(\.isEnabled).map(\.id), functionKeys, context)
        XCTAssertEqual(manager.ruleCollections.filter(\.isEnabled).map(\.id), functionKeys, context)
        XCTAssertEqual(rules, [], context)
        XCTAssertEqual(manager.customRules, [], context)
        let config = try String(contentsOf: file("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(config.contains("macOS Function Keys"), context)
        XCTAssertFalse(config.contains("f20 f19"), context)
        // A later edit proves nothing left behind refuses the next save.
        let saved = await manager.saveCustomRule(CustomRule(input: "f18", action: .keystroke(key: "f17")))
        XCTAssertTrue(saved, context)
    }

    func testResetLeavesOnlyFunctionKeys() async throws {
        manager.onError = { XCTFail($0) }
        try await manager.resetToDefaults()
        try await assertReset("working setup")
        XCTAssertFalse(ConfigBackupManager(configPath: file("keypath.kbd").path).getAvailableBackups().isEmpty)
    }

    func testResetWorksWhenAnyFileIsDamaged() async throws {
        for name in ["keypath.kbd", "RuleCollections.json", "CustomRules.json", "installed-packs.json", "AppKeymaps.json", "DeviceSelection.json"] {
            let damaged = Data("{ damaged".utf8)
            try damaged.write(to: file(name))
            try await manager.resetToDefaults()
            try await assertReset("damaged \(name)")
            XCTAssertTrue(try setAsideCopies(of: name).contains(damaged), "\(name) was lost")
        }
    }

    private func setAsideCopies(of name: String) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("\(name).set-aside-") }
            .map { try Data(contentsOf: file($0)) }
    }

    /// One damaged file must not cost the good ones their copy.
    func testResetKeepsGoodRulesWhenAnotherFileIsDamaged() async throws {
        let rules = try Data(contentsOf: file("CustomRules.json"))
        try Data("{ damaged".utf8).write(to: file("RuleCollections.json"))
        try await manager.resetToDefaults()
        XCTAssertEqual(try setAsideCopies(of: "CustomRules.json"), [rules])
    }

    /// With no rule groups file, the backup holds only the configuration.
    func testResetKeepsCustomRulesWhenTheRuleGroupsFileIsMissing() async throws {
        let rules = try Data(contentsOf: file("CustomRules.json"))
        try FileManager.default.removeItem(at: file("RuleCollections.json"))
        try await manager.resetToDefaults()
        try await assertReset("missing rule groups")
        XCTAssertEqual(try setAsideCopies(of: "CustomRules.json"), [rules])
    }

    func testAppShortcutsCanBeSavedAfterDamagedOnesAreSetAside() async throws {
        let store = AppKeymapStore.testStore(at: file("AppKeymaps.json"))
        let shortcut = AppKeymap(bundleIdentifier: "test.app", displayName: "Test App",
                                 overrides: [AppKeyOverride(inputKey: "a", action: .keystroke(key: "b"))])
        let service = manager.configurationService
        func save() async throws {
            try await service.operationGate.withOperation { @MainActor permit in
                try await service.importKarabinerAppKeymaps([shortcut], store: store, mutationPermit: permit)
            }
        }
        try await save()
        try Data("{ damaged".utf8).write(to: file("AppKeymaps.json"))
        try await manager.resetToDefaults()
        try await save()
        let saved = try await store.loadForMutation().map(\.mapping.bundleIdentifier)
        XCTAssertEqual(saved, ["test.app"])
    }

    /// The defaults are already saved, so a file it cannot move must not report failure.
    func testResetFinishesWhenADamagedFileCannotBeMoved() async throws {
        let locked = file("AppKeymaps.json")
        try Data("{ damaged".utf8).write(to: locked)
        try Data("{ damaged".utf8).write(to: file("DeviceSelection.json"))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        try await manager.resetToDefaults()
        XCTAssertEqual(manager.ruleCollections.filter(\.isEnabled).map(\.id), [RuleCollectionIdentifier.macFunctionKeys])
        XCTAssertEqual(manager.customRules, [])
        XCTAssertEqual(try setAsideCopies(of: "DeviceSelection.json").count, 1, "One failure must not skip the other file")
    }

    /// The confirmation says these two stay.
    func testResetKeepsTheKeyboardLayoutAndAppSpecificRules() async throws {
        manager.onError = { XCTFail($0) }
        _ = await manager.setActiveKeymap("colemak", includePunctuation: false)
        let store = AppKeymapStore.testStore(at: file("AppKeymaps.json"))
        let shortcut = AppKeymap(bundleIdentifier: "test.app", displayName: "Test App",
                                 overrides: [AppKeyOverride(inputKey: "f18", action: .keystroke(key: "f17"))])
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            try await service.importKarabinerAppKeymaps([shortcut], store: store, mutationPermit: permit)
        }
        try await manager.resetToDefaults()
        XCTAssertEqual(manager.activeKeymapId, "colemak")
        XCTAssertEqual(Set(manager.ruleCollections.filter(\.isEnabled).map(\.id)),
                       [RuleCollectionIdentifier.keymapLayout, RuleCollectionIdentifier.macFunctionKeys])
        XCTAssertEqual(manager.customRules, [])
        let kept = try await store.loadForMutation().map(\.mapping.bundleIdentifier)
        XCTAssertEqual(kept, ["test.app"])
        let config = try String(contentsOf: file("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(config.contains("(include keypath-apps.kbd)"))
    }

    /// A process run as root can leave a lock this user may not open.
    func testResetReplacesALockItCannotOpen() async throws {
        let gateLock = ConfigurationOperationGate.lockFileURL(for: directory)
        for lock in [gateLock, RecoverableRuleWrite.lockURL(directory)] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lock.path)
            try await manager.resetToDefaults()
            try await assertReset(lock.lastPathComponent)
        }
    }

    func testResetLeavesAUsableLockAlone() async throws {
        let locks = [ConfigurationOperationGate.lockFileURL(for: directory), RecoverableRuleWrite.lockURL(directory)]
        func inodes() throws -> [Int?] {
            try locks.map { try FileManager.default.attributesOfItem(atPath: $0.path)[.systemFileNumber] as? Int }
        }
        let before = try inodes()
        try await manager.resetToDefaults()
        XCTAssertEqual(try inodes(), before)
    }

    func testResetKeepsRecordsOfPacksThisBuildDoesNotKnow() async throws {
        try await tracker.upsert(InstalledPackRecord(packID: "com.example.newer", version: "1", installedAt: Date(), quickSettingValues: [:]))
        try await manager.resetToDefaults()
        let installed = await tracker.allInstalled().map(\.packID)
        XCTAssertEqual(installed, ["com.example.newer"])
    }

    func testResetWorksWhenAFileCannotBeRead() async throws {
        for name in ["keypath.kbd", "RuleCollections.json", "CustomRules.json"] {
            let before = try Data(contentsOf: file(name))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file(name).path)
            try await manager.resetToDefaults()
            try await assertReset("unreadable \(name)")
            // Earlier rounds leave copies of this file too, so look through all of them.
            for copy in try FileManager.default.contentsOfDirectory(atPath: directory.path) where copy.hasPrefix("\(name).set-aside-") {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(copy).path)
            }
            XCTAssertTrue(try setAsideCopies(of: name).contains(before), name)
        }
    }

    func testResetClearsAnInterruptedSaveThatRecoveryRefuses() async throws {
        for scope in [RecoverableRuleWrite.Scope.rules, .packRules, .rawConfig, .deviceRules, .appKeymaps] {
            let journal = RecoverableRuleWrite.journalURL(directory, scope: scope)
            let damaged = Data("{ damaged".utf8)
            try damaged.write(to: journal)
            try await manager.resetToDefaults()
            try await assertReset("\(scope)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path), "\(scope)")
            let kept = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: directory.path)
                .first { $0.hasPrefix("\(journal.lastPathComponent).set-aside-") })
            XCTAssertEqual(try Data(contentsOf: file(kept)), damaged)
        }
    }

    /// A launch turns the rules of installed packs back on, so a leftover record undid Reset.
    func testResetIsNotUndoneByInstalledPacks() async throws {
        let rulePack = try XCTUnwrap(PackRegistry.starterKit.first { $0.id == PackRegistry.homeRowArrows.id })
        let visual = try XCTUnwrap(PackRegistry.starterKit.first(where: \.visualOnly))
        for pack in [rulePack, visual] {
            try await tracker.upsert(InstalledPackRecord(packID: pack.id, version: pack.version, installedAt: Date(), quickSettingValues: [:]))
        }
        try await manager.resetToDefaults()
        let installed = await tracker.allInstalled().map(\.packID)
        XCTAssertEqual(installed, [visual.id], "A visual pack owns no rules")
        await manager.bootstrap()
        try await assertReset("after another launch")
    }

    /// The settings that packs replaced belong to the setup that Reset replaces.
    func testResetSetsAsideWhatPacksReplaced() async throws {
        let id = PackRegistry.vallackSystem.id
        try PackCollectionSnapshot.save(PackCollectionSnapshot(packID: id, entries: []), configDirectory: directory)
        let legacy = Data(#"{"homeRowModsEnabled":true,"homeRowLayerTogglesEnabled":false}"#.utf8)
        try legacy.write(to: file("vallack-system-snapshot.json"))
        try await manager.resetToDefaults()
        try await assertReset("old pack settings")
        XCTAssertNil(try PackCollectionSnapshot.loadForMutation(for: id, configDirectory: directory))
        XCTAssertNil(try PackCollectionSnapshot.loadLegacyVallackForMutation(configDirectory: directory))
        XCTAssertEqual(try setAsideCopies(of: "vallack-system-snapshot.json"), [legacy])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix("pack-snapshots.set-aside-") })
    }

    func testResetWaitsForAnEditInProgress() async throws {
        let manager = try XCTUnwrap(manager)
        var reset: Task<Void, Error>?
        try await manager.configurationService.operationGate.withOperation { @MainActor _ in
            reset = Self.startReset(manager)
            for _ in 0 ..< 2000 {
                await Task.yield()
            }
            let rules = try await manager.customRulesStore.loadForMutation()
            XCTAssertEqual(rules.count, 1, "Reset must not write during another save")
        }
        try await reset?.value
        try await assertReset("after waiting")
    }

    /// Detached, so it does not inherit the permit of the edit in progress.
    private static func startReset(_ manager: RuleCollectionsManager) -> Task<Void, Error> {
        Task.detached { try await manager.resetToDefaults() }
    }
}
