import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// Phase 4c: pack installs go through admission. One click when nothing the
/// user has would change; a preview only on a choice or a block; automatic
/// resolutions summarised; declared pack conflicts and requirements enforced.
@MainActor
final class PackInstallPreviewTests: KeyPathTestCase {
    private var directory: URL!
    private var manager: RuleCollectionsManager!
    private var tracker: InstalledPackTracker!
    private let allowAll = BackendCapabilityProfile { _ in true }

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        let suite = "KeyPathTests.pack-preview.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
            keymapPreferences: defaults, preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: tracker, notificationCenter: NotificationCenter()
        )
        manager.ruleCollections = []
        manager.customRules = []
        try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: collections, customStore: rules)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        manager = nil; tracker = nil; directory = nil
        try await super.tearDown()
    }

    private func bindingPack(id: String = "com.keypath.test.preview", inputs: [String]) -> Pack {
        Pack(id: id, version: "1", name: "Preview Pack", tagline: "t", shortDescription: "s", longDescription: "",
             category: "Test", iconSymbol: "testtube.2",
             bindings: inputs.map { PackBindingTemplate(input: $0, output: "f14", title: $0) })
    }

    func testCleanPackNeedsNoConfirmation() async {
        let preview = await PackInstaller.testInstaller().admissionPreview(for: bindingPack(inputs: ["f13"]), manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll)
        XCTAssertFalse(preview.requiresConfirmation)
        XCTAssertTrue(preview.items.isEmpty)
        XCTAssertTrue(preview.summaryLines.isEmpty)
    }

    /// Phase 4d: the live environment reaches the preview. A pack on the
    /// reserved Caps key installs in one click and the move is summarised.
    func testPackOnTheReservedCapsKeyInstallsWithANote() async {
        manager.admissionEnvironment = .init(capsIntermediate: "f18")
        let preview = await PackInstaller.testInstaller().admissionPreview(for: bindingPack(inputs: ["f18"]), manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll)
        XCTAssertFalse(preview.requiresConfirmation)
        XCTAssertEqual(preview.summaryLines.count, 1)
        XCTAssertTrue(preview.summaryLines[0].contains("Caps Lock will use F19 instead"), preview.summaryLines[0])
    }

    func testConflictWithAnExistingRuleNeedsAChoiceAndOffersThatRule() async throws {
        let mine = CustomRule(title: "Mine", input: "f13", action: .keystroke(key: "f15"))
        manager.customRules = [mine]
        let pack = bindingPack(inputs: ["f13"])
        let preview = await PackInstaller.testInstaller().admissionPreview(for: pack, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll)
        XCTAssertTrue(preview.needsChoice)
        XCTAssertFalse(preview.isBlocked)
        XCTAssertEqual(preview.disableOptions.map(\.id), [mine.id])
        XCTAssertEqual(preview.disableOptions.first?.label, "Turn off Mine")
        XCTAssertEqual(preview.items.first?.presentation.title, "Key conflict on f13")

        // Install rereads the persisted rules before applying any choices.
        try await manager.configurationService.saveRuleState(
            ruleCollections: [], customRules: [mine],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        do {
            _ = try await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: tracker, admission: .checked)
            XCTFail("expected needsReview")
        } catch let PackInstaller.InstallError.needsReview(p) {
            XCTAssertEqual(p.disableOptions.map(\.id), [mine.id])
        }
        let installedAfterReview: Bool = await tracker.isInstalled(packID: pack.id)
        XCTAssertFalse(installedAfterReview)
    }

    func testConfirmedInstallTurnsOffTheChosenRuleAndInstalls() async throws {
        let mine = CustomRule(title: "Mine", input: "f13", action: .keystroke(key: "f15"))
        manager.customRules = [mine]
        try await manager.configurationService.saveRuleState(
            ruleCollections: [], customRules: [mine],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        let pack = bindingPack(inputs: ["f13"])
        _ = try await PackInstaller.testInstaller().install(
            pack, manager: manager, installedPackTracker: tracker,
            admission: .confirmed(disablingCollections: [], disablingRules: [mine.id], removingPacks: [])
        )
        let installedAfterConfirm: Bool = await tracker.isInstalled(packID: pack.id)
        XCTAssertTrue(installedAfterConfirm)
        XCTAssertEqual(manager.customRules.first { $0.id == mine.id }?.isEnabled, false)
        XCTAssertTrue(manager.customRules.contains { $0.packSource == pack.id && $0.input == "f13" && $0.isEnabled })
    }

    func testReorderedChordCanBeSkippedWhileInstallingOtherBindings() async throws {
        let installer = PackInstaller.testInstaller()
        let installed = CustomRule(title: "Installed Chord", input: "f13 f14", action: .keystroke(key: "f15"),
                                   createdAt: Date(timeIntervalSince1970: 100),
                                   packSource: "com.keypath.test.existing")
        try await manager.configurationService.saveRuleState(
            ruleCollections: [], customRules: [installed],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        let pack = bindingPack(inputs: ["f14 f13", "f16"])
        let skip: PackInstallPreview.Binding
        do {
            _ = try await installer.install(pack, manager: manager, installedPackTracker: tracker, admission: .checked)
            return XCTFail("Expected a preview for the matching chord")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertEqual(preview.disableOptions.map(\.id), [installed.id])
            skip = try XCTUnwrap(preview.items.flatMap(\.skipOptions).first?.id)
            XCTAssertEqual(skip, .rule(input: "f14 f13"))
        }

        let record = try await installer.install(
            pack, manager: manager, installedPackTracker: tracker,
            admission: .confirmed(disablingCollections: [], disablingRules: [], removingPacks: [], skippingBindings: [skip])
        )
        XCTAssertEqual(record.skippedRuleInputs, ["f14 f13"])
        let persisted = await tracker.record(for: pack.id)
        XCTAssertEqual(persisted?.skippedRuleInputs, ["f14 f13"])
        XCTAssertEqual(manager.customRules.first { $0.id == installed.id }, installed)
        XCTAssertEqual(manager.customRules.filter { $0.packSource == pack.id }.map(\.input), ["f16"])
    }

    func testChordGroupInstallDisablesOnlyTheSkippedChord() async throws {
        let installer = PackInstaller.testInstaller()
        let installed = CustomRule(title: "Installed Chord", input: "f13 f14", action: .keystroke(key: "f15"),
                                   createdAt: Date(timeIntervalSince1970: 100),
                                   packSource: "com.keypath.test.existing")
        let chosenChord = ChordDefinition(id: UUID(), keys: ["f14", "f13"], action: .keystroke(key: "f16"))
        let remaining = ChordDefinition(id: UUID(), keys: ["f17", "f18"], action: .keystroke(key: "f19"))
        let config = ChordGroupsConfig(groups: [
            ChordGroup(id: UUID(), name: "pack-chords", timeout: 200, chords: [chosenChord, remaining]),
        ])
        let id = RuleCollectionIdentifier.chordGroups
        let collection = RuleCollection(id: id, name: "Chord Groups", summary: "", category: .custom, mappings: [],
                                        isEnabled: false, icon: "star", tags: [], targetLayer: .base,
                                        momentaryActivator: nil, configuration: .chordGroups(config))
        try await manager.configurationService.saveRuleState(
            ruleCollections: [collection], customRules: [installed],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )

        do {
            _ = try await installer.install(PackRegistry.chordGroups, manager: manager, installedPackTracker: tracker, admission: .checked)
            return XCTFail("Expected a preview for the incoming chord")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertEqual(preview.items.flatMap(\.skipOptions).map(\.id),
                           [.chord(collectionID: id, chordID: chosenChord.id)])
        }
        _ = try await installer.install(
            PackRegistry.chordGroups, manager: manager, installedPackTracker: tracker,
            admission: .confirmed(disablingCollections: [], disablingRules: [], removingPacks: [],
                                  skippingBindings: [.chord(collectionID: id, chordID: chosenChord.id)])
        )
        let saved = try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
        XCTAssertTrue(saved.isEnabled)
        XCTAssertEqual(saved.configuration.chordGroupsConfig?.groups[0].chords.map(\.isEnabled), [false, true])
        XCTAssertEqual(manager.customRules.first { $0.id == installed.id }, installed)
    }

    func testUnresolvedBindingDoesNotRemoveAnotherPack() async throws {
        let installer = PackInstaller.testInstaller()
        let existingPackID = "com.keypath.test.\(UUID().uuidString)"
        let chosenRemoval = CustomRule(title: "Other Pack", input: "f13", action: .keystroke(key: "f15"),
                                       packSource: existingPackID)
        let unresolved = CustomRule(title: "My Shortcut", input: "f14", action: .keystroke(key: "f16"))
        try await tracker.upsert(InstalledPackRecord(packID: existingPackID, version: "1"))
        try await manager.configurationService.saveRuleState(
            ruleCollections: [], customRules: [chosenRemoval, unresolved],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        let incoming = bindingPack(inputs: ["f13", "f14"])
        do {
            _ = try await installer.install(
                incoming, manager: manager, installedPackTracker: tracker,
                admission: .confirmed(disablingCollections: [], disablingRules: [], removingPacks: [existingPackID])
            )
            XCTFail("Expected review of the remaining shortcut")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertTrue(preview.disableOptions.contains { $0.id == unresolved.id })
        }
        let stillInstalled = await tracker.isInstalled(packID: existingPackID)
        XCTAssertTrue(stillInstalled)
        XCTAssertEqual(manager.customRules.first { $0.id == chosenRemoval.id }?.isEnabled, true)
    }

    func testCollectionPackConflictOffersTheOtherCollection() async {
        let other = RuleCollection(id: UUID(), name: "Other", summary: "", category: .custom,
                                   mappings: [KeyMapping(input: "f", action: .keystroke(key: "x"))],
                                   isEnabled: true, icon: "star", tags: [], targetLayer: .base,
                                   momentaryActivator: nil, configuration: .list)
        manager.ruleCollections = [other]
        let preview = await PackInstaller.testInstaller().admissionPreview(for: PackRegistry.homeRowArrows, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll)
        XCTAssertTrue(preview.needsChoice, "\(preview.items)")
        XCTAssertTrue(preview.disableOptions.contains { $0.id == other.id })
        XCTAssertFalse(preview.disableOptions.contains { $0.id == RuleCollectionIdentifier.homeRowArrows })
    }

    func testNavigationSystemInstallsWithoutAnArrowsWarning() async throws {
        let installer = PackInstaller.testInstaller()
        let pack = PackRegistry.vallackSystem
        let arrowsID = RuleCollectionIdentifier.homeRowArrows
        let catalog = RuleCollectionCatalog().defaultCollections()

        for arrowsWereEnabled in [false, true] {
            let collections = catalog.map { collection in
                var collection = collection
                if collection.id == arrowsID { collection.isEnabled = arrowsWereEnabled }
                return collection
            }
            manager.ruleCollections = collections
            try await manager.configurationService.saveRuleState(
                ruleCollections: collections, customRules: [],
                collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
            )
            if arrowsWereEnabled {
                let arrowsRecord = try await installer.reconcileInstallRecord(for: PackRegistry.homeRowArrows, manager: manager,
                                                                              installedPackTracker: tracker)
                XCTAssertNotNil(arrowsRecord)
            }
            let preview = await installer.admissionPreview(for: pack, manager: manager, installedPackTracker: tracker)
            XCTAssertFalse(preview.requiresConfirmation, "\(preview.items)")
            XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, arrowsWereEnabled)
        }

        let record = try await installer.install(pack, manager: manager, installedPackTracker: tracker, admission: .checked)
        XCTAssertEqual(record.managedCollectionSnapshot?.entries.first { $0.collectionID == arrowsID }?.wasEnabled, true)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, false)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == pack.associatedCollectionID }?.isEnabled, true)

        await manager.bootstrap()
        XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, false)

        try await installer.uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
        let arrowsRecord = await tracker.record(for: PackRegistry.homeRowArrows.id)
        XCTAssertNotNil(arrowsRecord)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, true)
    }

    func testNavigationSystemResolvesOnlyConfirmedConflicts() async throws {
        var settingsPrompts = 0
        let installer = PackInstaller(applyManagedDefault: {
            settingsPrompts += 1
            return true
        })
        let pack = PackRegistry.vallackSystem
        let arrowsID = RuleCollectionIdentifier.homeRowArrows
        let catalog = RuleCollectionCatalog().defaultCollections()
        var arrows = try XCTUnwrap(catalog.first { $0.id == arrowsID })
        arrows.isEnabled = true
        var mods = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.homeRowMods })
        var modifierConfig = try XCTUnwrap(mods.configuration.homeRowModsConfig)
        modifierConfig.enabledKeys = ["a"]
        modifierConfig.keySelection = .custom
        mods.configuration = .homeRowMods(modifierConfig)
        mods.isEnabled = true
        let customRule = CustomRule(title: "My J shortcut", input: "j", action: .keystroke(key: "f15"))
        let other = RuleCollection(id: UUID(), name: "My Q shortcut", summary: "", category: .custom,
                                   mappings: [KeyMapping(input: "q", action: .keystroke(key: "f14"))],
                                   isEnabled: true, icon: "star", tags: [], targetLayer: .base,
                                   momentaryActivator: nil, configuration: .list)
        let collections = [arrows, mods, other]
        manager.ruleCollections = collections
        manager.customRules = [customRule]
        try await manager.configurationService.saveRuleState(
            ruleCollections: collections, customRules: [customRule],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        let arrowsRecord = try await installer.reconcileInstallRecord(for: PackRegistry.homeRowArrows, manager: manager,
                                                                      installedPackTracker: tracker)
        XCTAssertNotNil(arrowsRecord)

        do {
            _ = try await installer.install(pack, manager: manager, installedPackTracker: tracker, admission: .checked)
            XCTFail("Expected review of both custom shortcuts")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertEqual(Set(preview.disableOptions.map(\.id)), [customRule.id, other.id])
            XCTAssertTrue(preview.removeOptions.isEmpty)
        }
        do {
            _ = try await installer.install(
                pack, manager: manager, installedPackTracker: tracker,
                admission: .confirmed(disablingCollections: [], disablingRules: [customRule.id], removingPacks: [])
            )
            XCTFail("Expected review while the Q shortcut still conflicts")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertEqual(Set(preview.disableOptions.map(\.id)), [customRule.id, other.id])
        }
        XCTAssertEqual(manager.customRules.first?.isEnabled, true)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, true)
        XCTAssertEqual(settingsPrompts, 0)

        _ = try await installer.install(
            pack, manager: manager, installedPackTracker: tracker,
            admission: .confirmed(disablingCollections: [other.id], disablingRules: [customRule.id], removingPacks: [])
        )
        XCTAssertEqual(manager.customRules.first?.isEnabled, false)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == other.id }?.isEnabled, false)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == arrowsID }?.isEnabled, false)
        XCTAssertEqual(settingsPrompts, 1)
    }

    func testMissingRequiredAppBlocksWithAnInstallLink() async {
        let preview = await PackInstaller.testInstaller().admissionPreview(for: PackRegistry.kindaVim, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll,
                                                                           fileExists: { _ in false })
        XCTAssertTrue(preview.isBlocked)
        XCTAssertEqual(preview.blockingItems.first?.presentation.options.map(\.label), ["Install KindaVim"])
        XCTAssertTrue(preview.disableOptions.isEmpty)
    }

    func testDeclaredPackConflictOffersRemovingTheInstalledPack() async throws {
        try await tracker.upsert(InstalledPackRecord(packID: PackRegistry.kindaVim.id, version: "1", installedAt: Date()))
        let vim = try XCTUnwrap(PackRegistry.pack(id: "com.keypath.pack.vim-navigation"))
        let preview = await PackInstaller.testInstaller().admissionPreview(for: vim, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll,
                                                                           fileExists: { _ in true })
        XCTAssertTrue(preview.needsChoice, "\(preview.items)")
        XCTAssertEqual(preview.removeOptions.map(\.packID), [PackRegistry.kindaVim.id])
    }

    func testHomeRowSwitchKeepsIndependentConflict() async throws {
        let installer = PackInstaller.testInstaller()
        let arrows = PackRegistry.homeRowArrows
        _ = try await installer.install(arrows, manager: manager, installedPackTracker: tracker)

        let mods = PackRegistry.homeRowMods
        let preview = await installer.admissionPreview(for: mods, manager: manager, installedPackTracker: tracker)
        XCTAssertEqual(preview.replacement?.packID, arrows.id)
        XCTAssertTrue(preview.requiresConfirmation)
        XCTAssertFalse(preview.items.contains { $0.severity == .needsChoice })
        XCTAssertTrue(preview.disableOptions.isEmpty)
        XCTAssertTrue(preview.removeOptions.isEmpty)

        let independent = CustomRule(title: "My shortcut", input: "d", action: .keystroke(key: "x"))
        manager.customRules = [independent]
        let withConflict = await installer.admissionPreview(for: mods, manager: manager, installedPackTracker: tracker)
        XCTAssertEqual(withConflict.replacement?.packID, arrows.id)
        XCTAssertEqual(withConflict.disableOptions.map(\.id), [independent.id])
    }

    func testHomeRowSwitchRestoresThePreviousSetupAfterReloadFails() async throws {
        let installer = PackInstaller.testInstaller()
        let arrows = PackRegistry.homeRowArrows
        let mods = PackRegistry.homeRowMods
        _ = try await installer.install(arrows, manager: manager, installedPackTracker: tracker)
        let choice = PackInstallAdmission.confirmed(disablingCollections: [], disablingRules: [], removingPacks: [arrows.id])
        let config = directory.appendingPathComponent("keypath.kbd")
        let records = directory.appendingPathComponent("installed-packs.json")
        let previousConfig = try Data(contentsOf: config)
        let previousRecords = try Data(contentsOf: records)

        var reloads = 0
        do {
            _ = try await installer.install(
                mods, manager: manager, reloadHandler: {
                    reloads += 1
                    if reloads == 1 {
                        return ReloadResult(success: false, response: nil, errorMessage: "rejected", disposition: .rejected)
                    }
                    return ReloadResult(success: true, response: nil, errorMessage: nil)
                }, installedPackTracker: tracker, admission: choice
            )
            XCTFail("Expected the candidate reload to fail")
        } catch PackInstaller.InstallError.saveFailed {}
        XCTAssertGreaterThan(reloads, 0)

        XCTAssertEqual(try Data(contentsOf: records), previousRecords)
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == arrows.associatedCollectionID && $0.isEnabled })
        XCTAssertEqual(try Data(contentsOf: config), previousConfig)

        _ = try await installer.install(mods, manager: manager, installedPackTracker: tracker, admission: choice)
        let recordsAfterSuccess = await tracker.allInstalled()
        XCTAssertEqual(recordsAfterSuccess.map(\.packID), [mods.id])
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == mods.associatedCollectionID && $0.isEnabled })
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == arrows.associatedCollectionID && !$0.isEnabled })
    }

    func testUncheckedInstallKeepsTheOldBehaviour() async throws {
        let mine = CustomRule(title: "Mine", input: "f13", action: .keystroke(key: "f15"))
        manager.customRules = [mine]
        let pack = bindingPack(inputs: ["f13"])
        // Pack wins silently, as before this phase (onboarding and programmatic callers).
        _ = try await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: tracker, admission: .unchecked)
        let installedUnchecked: Bool = await tracker.isInstalled(packID: pack.id)
        XCTAssertTrue(installedUnchecked)
    }
}
