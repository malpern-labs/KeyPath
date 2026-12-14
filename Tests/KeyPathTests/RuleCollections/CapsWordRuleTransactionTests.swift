import Foundation
@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CapsWordRuleTransactionTests: KeyPathTestCase {
    private var directory: URL!
    private var defaultsFixture: IsolatedPreferenceDefaults!
    private var manager: RuleCollectionsManager!
    private var tracker: InstalledPackTracker!

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaultsFixture = try IsolatedPreferenceDefaults()
        let defaults = defaultsFixture.defaults
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let devices = DeviceSelectionStore.testStore(at: directory.appendingPathComponent("DeviceSelections.json"))
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        let service = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules, deviceSelectionStore: devices
        )
        manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
            keymapPreferences: defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: tracker,
            notificationCenter: NotificationCenter()
        )
        manager.onRulesChanged = { .init(success: true, response: nil, errorMessage: nil, disposition: .applied) }
    }

    override func tearDown() async throws {
        manager = nil
        tracker = nil
        defaultsFixture = nil
        if let directory { try FileManager.default.removeItem(at: directory) }
        directory = nil
        try await super.tearDown()
    }

    private func collection(_ id: UUID) throws -> RuleCollection {
        try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
    }

    private func savedConfig() throws -> String {
        try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
    }

    func testCapsWordTriggersAreIndependentAcrossSavedEdits() async throws {
        let id = RuleCollectionIdentifier.capsLockRemap
        let shiftSaved = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: false))
        XCTAssertTrue(shiftSaved)
        XCTAssertFalse(try collection(id).isEnabled)
        XCTAssertTrue(try savedConfig().contains(CapsWordOptions.physicalShiftVirtualKey))

        let originalTap = try collection(id).configuration.tapHoldPickerConfig?.selectedTapOutput
        let shiftsOnly = CapsWordTriggers(manager.ruleCollections)
        XCTAssertTrue(shiftsOnly.active)
        XCTAssertTrue(shiftsOnly.bothShifts)
        XCTAssertFalse(shiftsOnly.capsLockTap)

        let tapSaved = await manager.editCapsWord(.capsLockTap(true))
        XCTAssertTrue(tapSaved)
        XCTAssertTrue(try collection(id).isEnabled)
        XCTAssertEqual(try collection(id).configuration.tapHoldPickerConfig?.selectedTapOutput, CapsWordOptions.tapOutput)

        XCTAssertTrue(CapsWordTriggers(manager.ruleCollections).capsLockTap)
        XCTAssertTrue(CapsWordTriggers(manager.ruleCollections).bothShifts)
        let pack = PackRegistry.capsLockToEscape
        let inferred = try await PackInstaller.testInstaller().reconcileInstallRecord(for: pack, manager: manager, installedPackTracker: tracker)
        XCTAssertNotNil(inferred)
        let tapCleared = await manager.editCapsWord(.capsLockTap(false))
        XCTAssertTrue(tapCleared)
        let stillInstalled = await tracker.isInstalled(packID: pack.id)
        XCTAssertFalse(stillInstalled)
        XCTAssertEqual(try collection(id).configuration.tapHoldPickerConfig?.selectedTapOutput, originalTap)
        XCTAssertFalse(try collection(id).isEnabled)
        XCTAssertTrue(try savedConfig().contains(CapsWordOptions.physicalShiftVirtualKey))
    }

    func testClearingCapsWordRestoresAnExistingTapChosenInThePicker() async throws {
        let id = RuleCollectionIdentifier.capsLockRemap
        await manager.updateCollectionTapOutput(id: id, tapOutput: "del")
        XCTAssertEqual(try collection(id).configuration.tapHoldPickerConfig?.selectedTapOutput, "del")
        await manager.updateCollectionTapOutput(id: id, tapOutput: CapsWordOptions.tapOutput)
        XCTAssertTrue(CapsWordTriggers(manager.ruleCollections).capsLockTap)
        let restored = await manager.editCapsWord(.capsLockTap(false))
        XCTAssertTrue(restored)
        XCTAssertTrue(try collection(id).isEnabled)
        XCTAssertEqual(try collection(id).configuration.tapHoldPickerConfig?.selectedTapOutput, "del")
    }

    func testChangingHoldKeepsRemapEnabledAfterTemporaryCapsWordTap() async throws {
        let id = RuleCollectionIdentifier.capsLockRemap
        let enabled = await manager.editCapsWord(.capsLockTap(true))
        XCTAssertTrue(enabled)
        await manager.updateCollectionHoldOutput(id: id, holdOutput: "lctl")
        let restored = await manager.editCapsWord(.capsLockTap(false))
        XCTAssertTrue(restored)
        let rule = try collection(id)
        XCTAssertTrue(rule.isEnabled)
        XCTAssertEqual(rule.configuration.tapHoldPickerConfig?.selectedHoldOutput, "lctl")
        XCTAssertFalse(CapsWordTriggers(manager.ruleCollections).capsLockTap)
    }

    func testExplicitRemapInstallSupersedesTemporaryPickerEnablement() async throws {
        let id = RuleCollectionIdentifier.capsLockRemap
        await manager.updateCollectionTapOutput(id: id, tapOutput: CapsWordOptions.tapOutput)
        XCTAssertTrue(CapsWordTriggers(manager.ruleCollections).capsLockTap)
        let pack = PackRegistry.capsLockToEscape
        _ = try await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: tracker)
        let restored = await manager.editCapsWord(.capsLockTap(false))
        XCTAssertTrue(restored)
        XCTAssertTrue(try collection(id).isEnabled)
        XCTAssertFalse(CapsWordTriggers(manager.ruleCollections).capsLockTap)
        let installed = await tracker.isInstalled(packID: pack.id)
        XCTAssertTrue(installed)
    }

    func testBothShiftAssignmentRequiresConsentAndReplacesBackupAtomically() async throws {
        let id = RuleCollectionIdentifier.backupCapsLock
        let packID = PackRegistry.backupCapsLock.id
        let installer = PackInstaller.testInstaller()
        _ = try await installer.install(PackRegistry.backupCapsLock, manager: manager, installedPackTracker: tracker)
        let backupConfig = try savedConfig()

        let unconfirmedChange = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: false))
        XCTAssertFalse(unconfirmedChange)
        XCTAssertEqual(try savedConfig(), backupConfig)

        manager.onRulesChanged = {
            .init(success: false, response: nil, errorMessage: "injected rejected reload", disposition: .rejected)
        }
        let rejected = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: true))
        XCTAssertFalse(rejected)
        XCTAssertTrue(try collection(id).isEnabled)
        let backupStillInstalled = await tracker.isInstalled(packID: packID)
        XCTAssertTrue(backupStillInstalled)
        XCTAssertEqual(try savedConfig(), backupConfig)

        manager.onRulesChanged = { .init(success: true, response: nil, errorMessage: nil, disposition: .applied) }
        let accepted = await manager.editCapsWord(.bothShiftKeys(true, replaceBackup: true))
        XCTAssertTrue(accepted)
        XCTAssertFalse(try collection(id).isEnabled)
        let backupRemoved = await tracker.isInstalled(packID: packID)
        XCTAssertFalse(backupRemoved)
        XCTAssertTrue(try savedConfig().contains(CapsWordOptions.physicalShiftVirtualKey))
        XCTAssertFalse(try savedConfig().contains("(lsft rsft) caps"))

        manager.onConflictResolution = { _ in .keepExisting }
        let keptCapsWord = await manager.toggleCollection(id: id, isEnabled: true)
        XCTAssertFalse(keptCapsWord)
        XCTAssertTrue(try savedConfig().contains(CapsWordOptions.physicalShiftVirtualKey))

        manager.onConflictResolution = { _ in .keepNew }
        _ = try await installer.install(PackRegistry.backupCapsLock, manager: manager, installedPackTracker: tracker)
        XCTAssertTrue(try collection(id).isEnabled)
        XCTAssertTrue(try savedConfig().contains("(lsft rsft) caps"))
        XCTAssertFalse(try savedConfig().contains(CapsWordOptions.physicalShiftVirtualKey))
    }
}
