import Foundation
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class SystemPackTransactionTests: KeyPathTestCase {
    private var preferences: IsolatedPreferenceDefaults!
    private var directory: URL!
    private var manager: RuleCollectionsManager!
    private var tracker: InstalledPackTracker!
    /// Exercise the real managed IDs/snapshot journal with a supported physical
    /// modifier. Actual Caps rejection is covered by GenericPackConfigTests.
    private let pack: Pack = {
        let original = PackRegistry.launcher
        return Pack(
            id: original.id, version: original.version, name: original.name,
            tagline: original.tagline, shortDescription: original.shortDescription,
            longDescription: original.longDescription, category: original.category,
            iconSymbol: original.iconSymbol, bindings: original.bindings,
            associatedCollectionID: original.associatedCollectionID,
            dependencies: original.dependencies,
            managedDefaults: original.managedDefaults.map { managed in
                let configuration = managed.defaultConfiguration.map { configuration in
                    guard let config = configuration.tapHoldPickerConfig else { return configuration }
                    return RuleCollectionConfiguration.tapHoldPicker(TapHoldPickerConfig(
                        inputKey: "rctl", tapOptions: config.tapOptions, holdOptions: config.holdOptions,
                        selectedTapOutput: config.selectedTapOutput, selectedHoldOutput: config.selectedHoldOutput
                    ))
                }
                return ManagedCollectionDefault(
                    collectionID: managed.collectionID, enableOnInstall: managed.enableOnInstall,
                    disableOnInstall: managed.disableOnInstall, defaultConfiguration: configuration,
                    displayName: managed.displayName
                )
            }
        )
    }()

    override func setUp() async throws {
        try await super.setUp()
        preferences = try IsolatedPreferenceDefaults()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
                                         keymapPreferences: preferences.defaults,
                                         preferencesService: PreferencesService(leaderDefaults: preferences.defaults, defaults: preferences.defaults),
                                         installedPackTracker: tracker)
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections().map { collection in
            var value = collection
            value.isEnabled = false
            return value
        }
        try await service.saveRuleState(ruleCollections: manager.ruleCollections, customRules: [], collectionStore: collections, customStore: rules)
        try await tracker.upsert(InstalledPackRecord(packID: "unrelated", version: "1", installedAt: Date(timeIntervalSince1970: 42)))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: ConfigurationOperationGate.lockFileURL(for: directory))
        manager = nil
        preferences = nil
        tracker = nil
        directory = nil
        try await super.tearDown()
    }

    private func files() throws -> [Data] {
        try ["keypath.kbd", "RuleCollections.json", "CustomRules.json", "installed-packs.json"].map {
            try Data(contentsOf: directory.appendingPathComponent($0))
        }
    }

    private static func reload(_ disposition: ReloadDisposition) -> ReloadResult {
        ReloadResult(success: disposition == .applied, response: nil, errorMessage: "injected \(disposition)", disposition: disposition)
    }

    @discardableResult
    private func install(using tracker: InstalledPackTracker? = nil) async throws -> InstalledPackRecord {
        try await PackInstaller.testInstaller().install(pack, managedDefaultPolicy: .useRecommended, manager: manager,
                                                        installedPackTracker: tracker ?? self.tracker)
    }

    func testSnapshotIsPresentInJournaledRecordBeforeRuntimeApplication() async throws {
        var reloads = 0
        manager.onRulesChanged = {
            reloads += 1
            let record = await self.tracker.record(for: self.pack.id)
            XCTAssertEqual(record?.managedCollectionSnapshot?.packID, self.pack.id)
            XCTAssertFalse(record?.managedCollectionSnapshot?.entries.isEmpty ?? true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(self.directory, scope: .packRules).path))
            return Self.reload(.applied)
        }
        let record = try await install()
        XCTAssertEqual(reloads, 1)
        let fresh = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        let restoredRecord = await fresh.record(for: pack.id)
        XCTAssertEqual(restoredRecord?.packID, record.packID)
        XCTAssertEqual(restoredRecord?.version, record.version)
        XCTAssertEqual(restoredRecord?.quickSettingValues, record.quickSettingValues)
        XCTAssertEqual(restoredRecord?.managedCollectionSnapshot?.entries, record.managedCollectionSnapshot?.entries)
        // Tracker dates use its existing ISO-8601 seconds precision.
        let restoredDate = try XCTUnwrap(restoredRecord?.managedCollectionSnapshot?.snapshotDate)
        let originalDate = try XCTUnwrap(record.managedCollectionSnapshot?.snapshotDate)
        XCTAssertLessThan(abs(restoredDate.timeIntervalSince(originalDate)), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(directory, scope: .packRules).path))
    }

    func testCompetingSystemPackCannotReplaceOwnerOrItsRestorePoint() async throws {
        try await install()
        let before = try files()
        let collections = manager.ruleCollections
        let incoming = Pack(
            id: UUID().uuidString, version: "1", name: "Another system", tagline: "",
            shortDescription: "", longDescription: "", category: "", iconSymbol: "", bindings: [],
            associatedCollectionID: pack.associatedCollectionID,
            managedDefaults: [ManagedCollectionDefault(
                collectionID: RuleCollectionIdentifier.capsLockRemap, displayName: "Caps Lock"
            )]
        )
        XCTAssertTrue(collections.contains { $0.id == incoming.associatedCollectionID && $0.isEnabled })
        let inferred = try await PackInstaller.testInstaller().reconcileInstallRecord(
            for: incoming, manager: manager, installedPackTracker: tracker
        )
        XCTAssertNil(inferred)
        XCTAssertEqual(try files(), before)

        let reverse = PackDependencyChecker.overlappingSystemPacks(for: pack, installed: [incoming])
        XCTAssertEqual(reverse.map(\.id), [incoming.id])

        // Simulate a crash during removal. Admission must check the recovered
        // owner even though the staged metadata no longer lists it.
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            _ = try await service.stageRuleState(
                ruleCollections: [], customRules: [], collectionStore: self.manager.ruleCollectionStore,
                customStore: self.manager.customRulesStore, mutationPermit: permit,
                packRecord: .init(tracker: self.tracker, removing: self.pack.id),
                preferenceDefaults: self.preferences.defaults
            )
        }
        let staged = await tracker.record(for: pack.id)
        XCTAssertNil(staged)
        var reloads = 0
        manager.onRulesChanged = {
            reloads += 1
            XCTAssertEqual(try? self.files(), before)
            return Self.reload(.applied)
        }
        let admissions: [PackInstallAdmission] = [
            .unchecked, .checked, .confirmed(disablingCollections: [], disablingRules: [], removingPacks: [pack.id]),
        ]
        for admission in admissions {
            do {
                try await PackInstaller.testInstaller().install(
                    incoming, manager: manager, installedPackTracker: tracker, admission: admission
                )
                XCTFail("Overlapping system packs must not share a restore point")
            } catch let PackInstaller.InstallError.mutuallyExclusive(conflicts) {
                XCTAssertEqual(conflicts.map(\.id), [pack.id])
                XCTAssertEqual(conflicts.map(\.name), [pack.name])
            }
            XCTAssertEqual(reloads, 1, "Only journal recovery should reload")
            XCTAssertEqual(try files(), before)
            XCTAssertEqual(manager.ruleCollections, collections)
            XCTAssertEqual(manager.committedRuleCollections, collections)
        }
    }

    func testSystemPackClaimsAllowReinstallDisjointSystemsAndStandaloneChildren() {
        let vallack = PackRegistry.vallackSystem
        let child = PackRegistry.homeRowMods
        let installed = [pack, vallack, child]
        for candidate in installed {
            XCTAssertTrue(PackDependencyChecker.overlappingSystemPacks(for: candidate, installed: installed).isEmpty)
        }
    }

    /// Something else can turn the pack's own rules off while its record stays.
    private func turnOnAgainAfterItsRulesWentOff(
        forgettingEmbeddedSnapshot: Bool = false, changingCapsTapTo newTap: String? = nil
    ) async throws -> (mine: RuleCollection, record: InstalledPackRecord) {
        let caps = RuleCollectionIdentifier.capsLockRemap
        let index = try XCTUnwrap(manager.ruleCollections.firstIndex { $0.id == caps })
        let config = try XCTUnwrap(manager.ruleCollections[index].configuration.tapHoldPickerConfig)
        manager.ruleCollections[index].configuration = .tapHoldPicker(TapHoldPickerConfig(
            inputKey: "rctl", tapOptions: config.tapOptions, holdOptions: config.holdOptions,
            selectedTapOutput: "bspc", selectedHoldOutput: "lsft"
        ))
        let mine = manager.ruleCollections[index]
        try await save()

        var installed = try await install()
        if forgettingEmbeddedSnapshot {
            let older = try XCTUnwrap(installed.managedCollectionSnapshot)
            let file = PackCollectionSnapshot.snapshotURL(for: pack.id, configDirectory: directory)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(older).write(to: file)
            installed.managedCollectionSnapshot = nil
            try await tracker.upsert(installed)
        }
        let own = try XCTUnwrap(manager.ruleCollections.firstIndex { $0.id == pack.associatedCollectionID })
        manager.ruleCollections[own].isEnabled = false
        if let newTap {
            manager.ruleCollections[index].configuration.updateSelectedTapOutput(newTap)
        }
        try await save()
        let whileOff = await tracker.packsOn()
        XCTAssertFalse(whileOff.contains(pack.id))

        let record = try await install()
        let on = await tracker.packsOn()
        XCTAssertTrue(on.contains(pack.id))
        return (mine, record)
    }

    private func save() async throws {
        try await manager.configurationService.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: [],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
    }

    private func assertRemovalRestores(_ mine: RuleCollection) async throws {
        try await PackInstaller.testInstaller().uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
        let restored = try XCTUnwrap(manager.ruleCollections.first { $0.id == mine.id })
        XCTAssertEqual(restored.configuration, mine.configuration)
        XCTAssertEqual(restored.isEnabled, mine.isEnabled)
    }

    func testTurningAPackOnAgainKeepsTheSettingsItFirstReplaced() async throws {
        let again = try await turnOnAgainAfterItsRulesWentOff()
        let entry = try XCTUnwrap(again.record.managedCollectionSnapshot?.entries.first { $0.collectionID == again.mine.id })
        XCTAssertEqual(try JSONDecoder().decode(RuleCollectionConfiguration.self, from: entry.configurationJSON), again.mine.configuration)
        XCTAssertEqual(entry.wasEnabled, again.mine.isEnabled)
        try await assertRemovalRestores(again.mine)
    }

    func testTurningAPackOnAgainSavesASettingChangedSince() async throws {
        let again = try await turnOnAgainAfterItsRulesWentOff(changingCapsTapTo: "caps")
        try await PackInstaller.testInstaller().uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
        let restored = try XCTUnwrap(manager.ruleCollections.first { $0.id == again.mine.id })
        XCTAssertEqual(restored.configuration.tapHoldPickerConfig?.selectedTapOutput, "caps")
        XCTAssertFalse(again.mine.isEnabled)
        XCTAssertTrue(restored.isEnabled, "An edited rule that is in use stays on")
    }

    func testTurningAnOlderPackOnAgainKeepsTheSettingsInItsFile() async throws {
        let again = try await turnOnAgainAfterItsRulesWentOff(forgettingEmbeddedSnapshot: true)
        try await assertRemovalRestores(again.mine)
    }

    func testRejectedInstallRestoresAllFilesAndOriginalCollections() async throws {
        let before = try files()
        let collections = manager.ruleCollections
        var reloads = 0
        manager.onRulesChanged = {
            reloads += 1
            XCTAssertEqual(self.manager.committedRuleCollections, collections)
            if reloads == 2 { XCTAssertEqual(try? self.files(), before) }
            return Self.reload(reloads == 1 ? .rejected : .applied)
        }
        do { try await install(); XCTFail("Rejected system pack must fail") }
        catch {}
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(manager.ruleCollections, collections)
        XCTAssertEqual(manager.committedRuleCollections, collections)
    }

    func testMetadataFailureDoesNotApplyOrLeaveSnapshotRecord() async throws {
        let before = try files()
        let collections = manager.ruleCollections
        let failing = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"), writeFile: { _, _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        manager.onRulesChanged = { XCTFail("Failed staging must not reload"); return Self.reload(.applied) }
        do { try await install(using: failing); XCTFail("Metadata write must fail") }
        catch {}
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(manager.ruleCollections, collections)
    }

    func testRejectedRemovalRestoresInstalledSnapshotWithoutDisablingMoreCollections() async throws {
        try await install()
        let before = try files()
        let collections = manager.ruleCollections
        var reloads = 0
        manager.onRulesChanged = {
            reloads += 1
            if reloads == 2 { XCTAssertEqual(try? self.files(), before) }
            return Self.reload(reloads == 1 ? .rejected : .applied)
        }
        do {
            try await PackInstaller.testInstaller().uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
            XCTFail("Rejected removal must fail")
        } catch {}
        XCTAssertEqual(reloads, 2, "A runtime rejection must not trigger a conflict-disable retry")
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(manager.ruleCollections, collections)
        let record = await tracker.record(for: pack.id)
        XCTAssertNotNil(record?.managedCollectionSnapshot)
    }

    func testPendingRemovalCommitsRestorationAndRemovesSnapshotRecord() async throws {
        let before = manager.ruleCollections
        try await install()
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.pending) }
        try await PackInstaller.testInstaller().uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
        XCTAssertEqual(reloads, 1)
        for managed in pack.managedDefaults {
            XCTAssertEqual(manager.ruleCollections.first { $0.id == managed.collectionID }, before.first { $0.id == managed.collectionID })
        }
        let record = await tracker.record(for: pack.id)
        XCTAssertNil(record)
    }

    func testInvalidEmbeddedSnapshotBlocksRemovalBeforeAnyWrite() async throws {
        var record = try await install()
        record.managedCollectionSnapshot = PackCollectionSnapshot(packID: pack.id, entries: [
            .init(collectionID: pack.managedDefaults[0].collectionID, wasEnabled: true, configurationJSON: Data("invalid".utf8))
        ])
        try await tracker.upsert(record)
        let before = try files()
        let collections = manager.ruleCollections
        manager.onRulesChanged = { XCTFail("Invalid restore data must not reload"); return Self.reload(.applied) }
        do {
            try await PackInstaller.testInstaller().uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
            XCTFail("Invalid saved settings must block removal")
        } catch {}
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(manager.ruleCollections, collections)
    }

    func testLegacySnapshotStillRestoresAnOlderInstallation() async throws {
        let original = manager.ruleCollections
        var record = try await install()
        let saved = try XCTUnwrap(record.managedCollectionSnapshot)
        record.managedCollectionSnapshot = nil
        try await tracker.upsert(record)
        try await withLegacySnapshot(JSONEncoder().encode(saved)) {
            self.manager.onRulesChanged = { Self.reload(.pending) }
            try await PackInstaller.testInstaller().uninstall(packID: self.pack.id, manager: self.manager, installedPackTracker: self.tracker)
            for managed in self.pack.managedDefaults {
                XCTAssertEqual(self.manager.ruleCollections.first { $0.id == managed.collectionID }, original.first { $0.id == managed.collectionID })
            }
            let installed = await self.tracker.record(for: self.pack.id)
            XCTAssertNil(installed)
        }
    }

    func testCorruptLegacySnapshotPreservesInstalledRevision() async throws {
        var record = try await install()
        record.managedCollectionSnapshot = nil
        try await tracker.upsert(record)
        let before = try files()
        let original = manager.ruleCollections
        try await withLegacySnapshot(Data("corrupt legacy snapshot".utf8)) {
            self.manager.onRulesChanged = { XCTFail("Corrupt restore data must not reload"); return Self.reload(.applied) }
            do {
                try await PackInstaller.testInstaller().uninstall(packID: self.pack.id, manager: self.manager, installedPackTracker: self.tracker)
                XCTFail("Unreadable legacy data must block removal")
            } catch {}
            XCTAssertEqual(try self.files(), before)
            XCTAssertEqual(self.manager.ruleCollections, original)
        }
    }

    private func withLegacySnapshot(_ data: Data, operation: () async throws -> Void) async throws {
        let url = PackCollectionSnapshot.snapshotURL(for: pack.id, configDirectory: directory)
        let previous = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        defer {
            if let previous { try? previous.write(to: url, options: .atomic) }
            else { try? FileManager.default.removeItem(at: url) }
        }
        try await operation()
    }

    func testOlderRecordsDecodeWithoutEmbeddedSnapshot() throws {
        let data = Data("{\"packID\":\"old\",\"version\":\"1\",\"installedAt\":0,\"quickSettingValues\":{}}".utf8)
        let record = try JSONDecoder().decode(InstalledPackRecord.self, from: data)
        XCTAssertNil(record.managedCollectionSnapshot)
    }
}
