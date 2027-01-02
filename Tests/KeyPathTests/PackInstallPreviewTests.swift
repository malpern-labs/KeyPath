import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Phase 4c: pack installs go through admission. One click when nothing the
/// user has would change; a preview only on a choice or a block; automatic
/// resolutions summarised; declared pack conflicts and requirements enforced.
@MainActor
final class PackInstallPreviewTests: KeyPathTestCase {
    private var directory: URL!
    private var manager: RuleCollectionsManager!
    private var tracker: InstalledPackTracker!
    private let suite = "KeyPathTests.pack-preview.\(UUID().uuidString)"
    private let allowAll = BackendCapabilityProfile { _ in true }

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try openStores()
        try await manager.configurationService.saveRuleState(
            ruleCollections: [], customRules: [],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
    }

    /// Reopening the same directory must not seed, repair or overwrite any files.
    private func openStores() throws {
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        manager = RuleCollectionsManager(
            ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
            keymapPreferences: defaults, preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: tracker, notificationCenter: NotificationCenter()
        )
        manager.ruleCollections = []
        manager.customRules = []
    }

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: ConfigurationOperationGate.lockFileURL(for: directory))
        }
        manager = nil; tracker = nil; directory = nil
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private func bindingPack(id: String = "com.keypath.test.preview", inputs: [String]) -> Pack {
        Pack(id: id, version: "1", name: "Preview Pack", tagline: "t", shortDescription: "s", longDescription: "",
             category: "Test", iconSymbol: "testtube.2",
             bindings: inputs.map { PackBindingTemplate(input: $0, output: "f14", title: $0) })
    }

    func testAPageWithAnOpenQuestionIsNeverReplaced() {
        typealias Page = PackDetailWindowController
        XCTAssertTrue(Page.keepsCurrentPage(isSamePack: true, turningOn: true, isAsking: true))
        XCTAssertTrue(Page.keepsCurrentPage(isSamePack: false, turningOn: true, isAsking: true))
        XCTAssertTrue(Page.keepsCurrentPage(isSamePack: true, turningOn: false, isAsking: false))
        XCTAssertFalse(Page.keepsCurrentPage(isSamePack: true, turningOn: true, isAsking: false))
        XCTAssertFalse(Page.keepsCurrentPage(isSamePack: false, turningOn: false, isAsking: false))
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

        try await installer.uninstall(packID: PackRegistry.chordGroups.id, manager: manager, installedPackTracker: tracker)
        let restored = try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
        XCTAssertFalse(restored.isEnabled)
        XCTAssertEqual(restored.configuration.chordGroupsConfig, config)
        let generated = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertFalse(generated.contains("(defchords pack-chords"))
    }

    private func packFiles() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: ["keypath.kbd", "CustomRules.json", "RuleCollections.json", "installed-packs.json"].map {
            try ($0, Data(contentsOf: directory.appendingPathComponent($0)))
        })
    }

    private func navigationOutput(for input: String, in config: String) throws -> String {
        func tokens(in block: String) throws -> [String] {
            let body = try XCTUnwrap(config.components(separatedBy: "(\(block)\n").dropFirst().first)
            return body.components(separatedBy: "\n").prefix { $0 != ")" }
                // A lone semicolon is a physical key in the generated grid.
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(";;") }
                .flatMap(KanataConfigTokenizer.tokenize)
        }
        let inputs = try tokens(in: "defsrc")
        let outputs = try tokens(in: "deflayer nav")
        XCTAssertEqual(inputs.count, outputs.count)
        let matches = zip(inputs, outputs).filter { $0.0 == input }
        XCTAssertEqual(matches.count, 1)
        return try XCTUnwrap(matches.first?.1)
    }

    func testKeptBindingSurvivesInterruptedSaveAndUninstallAfterRelaunch() async throws {
        let installer = PackInstaller.testInstaller()
        let pack = PackRegistry.vimNavigation
        let id = try XCTUnwrap(pack.associatedCollectionID)
        var collection = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == id })
        collection.isEnabled = false
        let customMapping = KeyMapping(input: "h", action: .keystroke(key: "f15"))
        let index = try XCTUnwrap(collection.mappings.firstIndex { $0.input == customMapping.input })
        collection.mappings[index] = customMapping
        let existing = CustomRule(title: "My navigation shortcut", input: "h", action: .keystroke(key: "f16"),
                                  createdAt: Date(timeIntervalSince1970: 100),
                                  targetLayer: collection.targetLayer)
        // Start with a complete profile so bootstrap doesn't need to add the
        // mandatory function keys when regenerating the recovered configuration.
        let profile = RuleCollectionCatalog().defaultCollections().map { $0.id == id ? collection : $0 }
        try await manager.configurationService.saveRuleState(
            ruleCollections: profile, customRules: [existing],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )

        let skip: PackInstallPreview.Binding
        do {
            try await installer.install(pack, manager: manager, installedPackTracker: tracker, admission: .checked)
            return XCTFail("The existing H binding must be reviewed")
        } catch let PackInstaller.InstallError.needsReview(preview) {
            XCTAssertEqual(preview.disableOptions.map(\.id), [existing.id])
            skip = try XCTUnwrap(preview.items.flatMap(\.skipOptions).first?.id)
            XCTAssertEqual(skip, .mapping(collectionID: id, input: "h"))
        }
        let installed = try await installer.install(
            pack, manager: manager, installedPackTracker: tracker,
            admission: .confirmed(disablingCollections: [], disablingRules: [], removingPacks: [], skippingBindings: [skip])
        )
        let applied = try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
        XCTAssertTrue(applied.isEnabled)
        XCTAssertFalse(applied.mappings.contains(customMapping))
        XCTAssertEqual(installed.skippedCollectionBindings, [.mapping(collectionID: id, index: index, mapping: customMapping)])
        let working = try packFiles()
        let generated = try String(decoding: XCTUnwrap(working["keypath.kbd"]), as: UTF8.self)
        XCTAssertEqual(try navigationOutput(for: "h", in: generated), "f16")

        // Simulate process loss after staging a different revision but before
        // reload and settlement. All four files must actually have changed.
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            _ = try await service.stageRuleState(
                ruleCollections: profile, customRules: [],
                collectionStore: self.manager.ruleCollectionStore, customStore: self.manager.customRulesStore,
                mutationPermit: permit, packRecord: .init(tracker: self.tracker, removing: pack.id),
                preferenceDefaults: self.manager.preferencesService.persistenceDefaults
            )
        }
        let interrupted = try packFiles()
        for (name, bytes) in working {
            XCTAssertNotEqual(interrupted[name], bytes, name)
        }

        try openStores()
        var recovered: [String: Data]?
        manager.onBeforeSave = { [unowned self] in recovered = try? packFiles() }
        manager.onError = { XCTFail($0) }
        await manager.bootstrap()
        // Inspect recovery before bootstrap regenerates the configuration.
        manager.onBeforeSave = nil
        XCTAssertEqual(recovered, working)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(directory, scope: .packRules).path))
        let relaunched = try packFiles()
        let regenerated = try String(decoding: XCTUnwrap(relaunched["keypath.kbd"]), as: UTF8.self)
        XCTAssertTrue(AppConfigGenerator.matchesManagedContent(regenerated, expected: generated))
        let persistedRules = try await manager.customRulesStore.loadForMutation()
        let persistedCollections = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(persistedRules, [existing])
        XCTAssertEqual(persistedCollections.first { $0.id == id }, applied)
        let owner = await tracker.packManagingCollection(id)
        XCTAssertEqual(owner?.packID, pack.id)
        let record = await tracker.record(for: pack.id)
        XCTAssertEqual(record?.skippedCollectionBindings, installed.skippedCollectionBindings)
        let visible = RuleCollectionsManager.assignmentRule(input: "h", layer: .navigation, in: manager.committedCustomRules)
        XCTAssertEqual(visible, existing)
        let active = try XCTUnwrap(manager.committedRuleCollections.first { $0.id == id })
        XCTAssertTrue(active.isEnabled)
        XCTAssertFalse(active.mappings.contains { $0.input == "h" })

        try await installer.uninstall(packID: pack.id, manager: manager, installedPackTracker: tracker)
        let restored = try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
        XCTAssertFalse(restored.isEnabled)
        XCTAssertEqual(restored.mappings, collection.mappings)
        XCTAssertEqual(manager.customRules.first { $0.id == existing.id }, existing)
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

        // Choosing a layout usually turns the rules on. Here another pack keeps them off.
        manager.onConflictResolution = { _ in XCTFail("There is nothing to ask about"); return .keepNew }
        await manager.updateCollectionLayerPreset(id: arrowsID, presetId: "vim")
        manager.onConflictResolution = nil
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

    private func saveVimNavigation(on: Bool) async throws {
        var vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation })
        vim.isEnabled = on
        try await manager.ruleCollectionStore.saveCollections([vim])
        manager.ruleCollections = [vim]
    }

    /// Turned on in Rules, a pack has no record. Its rules still own the keys.
    func testAPackTurnedOnInRulesStillConflicts() async throws {
        try await saveVimNavigation(on: true)
        let preview = await PackInstaller.testInstaller().admissionPreview(for: PackRegistry.kindaVim, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll,
                                                                           fileExists: { _ in true })
        XCTAssertTrue(preview.needsChoice, "\(preview.items)")
        XCTAssertEqual(preview.removeOptions.map(\.packID), ["com.keypath.pack.vim-navigation"])
        do {
            try await PackInstaller.testInstaller().install(PackRegistry.kindaVim, manager: manager, installedPackTracker: tracker, admission: .unchecked)
            XCTFail("Both packs want the same keys")
        } catch PackInstaller.InstallError.mutuallyExclusive {}
    }

    /// A switch in Rules has no room for the question, so nothing may change until the page asks it.
    func testASwitchLeavesAClashingPackOffForItsPage() async throws {
        try await saveVimNavigation(on: true)
        let result = try await PackInstaller.testInstaller().turnOnFromSwitch(PackRegistry.kindaVim, manager: manager,
                                                                              installedPackTracker: tracker)
        guard case let .needsPage(packID, reason) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(packID, PackRegistry.kindaVim.id)
        XCTAssertFalse(reason.isEmpty)
        let on = await tracker.packsOn()
        XCTAssertEqual(on, ["com.keypath.pack.vim-navigation"])
    }

    func testASwitchLeavesPackRulesOffWhenASystemPackOwnsThem() async throws {
        var nav = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == PackRegistry.vallackSystem.associatedCollectionID })
        nav.isEnabled = true
        try await manager.ruleCollectionStore.saveCollections([nav])
        manager.ruleCollections = [nav]
        try await tracker.upsert(InstalledPackRecord(packID: PackRegistry.vallackSystem.id, version: "1", installedAt: Date()))
        let result = try await PackInstaller.testInstaller().turnOnFromSwitch(PackRegistry.homeRowArrows, manager: manager,
                                                                              installedPackTracker: tracker)
        guard case .needsPage = result else { return XCTFail("\(result)") }
        XCTAssertEqual(manager.ruleCollections.filter(\.isEnabled).map(\.id), [nav.id])
    }

    func testASwitchTurnsOnAPackThatFits() async throws {
        let result = try await PackInstaller.testInstaller().turnOnFromSwitch(PackRegistry.homeRowArrows, manager: manager,
                                                                              installedPackTracker: tracker)
        XCTAssertEqual(result, .done)
    }

    /// A record left behind by rules that are off must not block another pack.
    func testAPackWhoseRulesAreOffDoesNotConflict() async throws {
        try await saveVimNavigation(on: false)
        try await tracker.upsert(InstalledPackRecord(packID: "com.keypath.pack.vim-navigation", version: "1", installedAt: Date()))
        let preview = await PackInstaller.testInstaller().admissionPreview(for: PackRegistry.kindaVim, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll,
                                                                           fileExists: { _ in true })
        XCTAssertFalse(preview.requiresConfirmation, "\(preview.items)")
    }

    /// A system pack owns other packs' rules until it is removed, even with its own rules off.
    func testASystemPackWithItsRulesOffStillConflicts() async throws {
        var nav = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == PackRegistry.vallackSystem.associatedCollectionID })
        nav.isEnabled = false
        try await manager.ruleCollectionStore.saveCollections([nav])
        manager.ruleCollections = [nav]
        try await tracker.upsert(InstalledPackRecord(packID: PackRegistry.vallackSystem.id, version: "1", installedAt: Date()))
        let preview = await PackInstaller.testInstaller().admissionPreview(for: PackRegistry.homeRowArrows, manager: manager,
                                                                           installedPackTracker: tracker, profile: allowAll)
        XCTAssertEqual(preview.removeOptions.map(\.packID), [PackRegistry.vallackSystem.id])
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

    func testReplacingNavigationSystemRollsBackAfterArrowsReloadIsRejected() async throws {
        let installer = PackInstaller.testInstaller()
        let navigation = PackRegistry.vallackSystem
        let arrows = PackRegistry.homeRowArrows
        _ = try await installer.install(navigation, manager: manager, installedPackTracker: tracker)
        let before = manager.snapshotRuleState()
        let files = ["keypath.kbd", "installed-packs.json", "RuleCollections.json"].map { directory.appendingPathComponent($0) }
        let original = try files.map { try Data(contentsOf: $0) }
        let preview = await installer.admissionPreview(for: arrows, manager: manager, installedPackTracker: tracker)
        XCTAssertEqual(preview.removeOptions.map(\.packID), [navigation.id])
        let choice = PackInstallAdmission.confirmed(
            disablingCollections: Set(preview.disableOptions.map(\.id)), disablingRules: [], removingPacks: [navigation.id]
        )

        var reloads = 0
        do {
            _ = try await installer.install(
                arrows, manager: manager, reloadHandler: {
                    reloads += 1
                    if reloads == 1 {
                        return ReloadResult(success: false, response: nil, errorMessage: "rejected", disposition: .rejected)
                    }
                    return ReloadResult(success: true, response: nil, errorMessage: nil)
                }, installedPackTracker: tracker, admission: choice
            )
            XCTFail("Expected the outgoing pack to survive a rejected reload")
        } catch PackInstaller.InstallError.saveFailed {}

        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(manager.snapshotRuleState(), before)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, original)

        _ = try await installer.install(arrows, manager: manager, installedPackTracker: tracker, admission: choice)
        let installed = await tracker.allInstalled()
        XCTAssertEqual(installed.map(\.packID), [arrows.id])
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == arrows.associatedCollectionID && $0.isEnabled })
        XCTAssertFalse(manager.ruleCollections.contains { $0.id == navigation.associatedCollectionID && $0.isEnabled })
    }

    func testReplacementReviewKeepsRemovalWhenRestoredSettingsConflict() async throws {
        let installer = PackInstaller.testInstaller()
        let navigation = PackRegistry.vallackSystem
        let arrows = PackRegistry.homeRowArrows
        let modsID = RuleCollectionIdentifier.homeRowMods
        var mods = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == modsID })
        mods.configuration = .homeRowMods(HomeRowModsConfig())
        mods.isEnabled = true
        try await manager.configurationService.saveRuleState(
            ruleCollections: [mods], customRules: [],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        _ = try await installer.install(navigation, manager: manager, installedPackTracker: tracker)
        let preview = await installer.admissionPreview(for: arrows, manager: manager, installedPackTracker: tracker)
        XCTAssertFalse(preview.disableOptions.contains { $0.id == modsID })

        do {
            _ = try await installer.install(
                arrows, manager: manager, installedPackTracker: tracker,
                admission: .confirmed(disablingCollections: Set(preview.disableOptions.map(\.id)),
                                      disablingRules: [], removingPacks: [navigation.id])
            )
            XCTFail("Expected the restored Home Row Mods settings to require review")
        } catch let PackInstaller.InstallError.needsReview(updated) {
            XCTAssertEqual(updated.removeOptions.map(\.packID), [navigation.id])
            XCTAssertTrue(updated.disableOptions.contains { $0.id == modsID })
            let installed = await tracker.isInstalled(packID: navigation.id)
            XCTAssertTrue(installed)

            _ = try await installer.install(
                arrows, manager: manager, installedPackTracker: tracker,
                admission: .confirmed(disablingCollections: Set(updated.disableOptions.map(\.id)),
                                      disablingRules: [], removingPacks: Set(updated.removeOptions.map(\.packID)))
            )
            let records = await tracker.allInstalled()
            XCTAssertEqual(records.map(\.packID), [arrows.id])
        }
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
