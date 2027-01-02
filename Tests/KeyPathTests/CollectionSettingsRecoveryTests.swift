import Foundation
@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CollectionSettingsRecoveryTests: KeyPathTestCase {
    private var directory: URL!
    private var manager: RuleCollectionsManager!
    private var layoutPreferences: UserDefaults!
    private var layoutSuite = ""

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let tracker = InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
        layoutSuite = "collection-settings-\(UUID().uuidString)"
        layoutPreferences = try XCTUnwrap(UserDefaults(suiteName: layoutSuite))
        manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service,
                                         keymapPreferences: layoutPreferences,
                                         preferencesService: PreferencesService(leaderDefaults: layoutPreferences, defaults: layoutPreferences),
                                         installedPackTracker: tracker,
                                         notificationCenter: NotificationCenter())
        manager.preferencesService.stageShortcutListGenerationInput(
            ShortcutListGenerationInput(triggerMode: .holdToShow, holdDelayPreset: .long, customHoldDelayMs: 200)
        )
        manager.ruleCollections = RuleCollectionCatalog().defaultCollections().map { collection in
            var disabled = collection
            disabled.isEnabled = false
            return disabled
        }
        manager.customRules = []
        try await persistFixture()
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        layoutPreferences?.removePersistentDomain(forName: layoutSuite)
        layoutPreferences = nil
        manager = nil
        directory = nil
        try await super.tearDown()
    }

    /// Editors reload after a refusal, and must not while someone is dragging a slider.
    func testOnlyRefusedEditsMakeEditorsReload() async {
        let runtime = RuntimeCoordinator(injectedConfigurationService: manager.configurationService,
                                         injectedRuleCollectionsManager: manager)
        let viewModel = KanataViewModel(manager: runtime)
        var disposition = ReloadDisposition.applied
        manager.onRulesChanged = { Self.reload(disposition) }
        let id = RuleCollectionIdentifier.autoShiftSymbols
        for timeout in [280, 280, 300] {
            await viewModel.updateAutoShiftSymbolsConfig(collectionId: id, config: AutoShiftSymbolsConfig(timeoutMs: timeout))
        }
        XCTAssertEqual(viewModel.refusedEdits, 0)
        disposition = .rejected
        await viewModel.updateAutoShiftSymbolsConfig(collectionId: id, config: AutoShiftSymbolsConfig(timeoutMs: 320))
        XCTAssertEqual(viewModel.refusedEdits, 1)
    }

    /// The Rules list once switched a pack's rules itself when the pack could not be turned off, so Cancel asked
    /// again and a refusal was tried twice.
    func testAPackTurnedOffFromTheListAsksOnceAndStaysOnWhenRefused() async throws {
        let runtime = RuntimeCoordinator(injectedConfigurationService: manager.configurationService,
                                         injectedRuleCollectionsManager: manager)
        let viewModel = KanataViewModel(manager: runtime)
        let pack = PackRegistry.leaderKey
        let id = try XCTUnwrap(pack.associatedCollectionID)
        var (asked, reloads, disposition) = (0, 0, ReloadDisposition.applied)
        manager.onRulesChanged = { reloads += 1; return Self.reload(disposition) }
        manager.onPrerequisiteResolution = { _ in .enableRequiredProvidersAndApply }
        let ready = await manager.updateSequencesConfig(
            id: RuleCollectionIdentifier.sequences, config: SequencesConfig(sequences: [.navigationPreset])
        )
        XCTAssertTrue(ready)
        func isOn() -> Bool {
            manager.ruleCollections.first { $0.id == id }?.isEnabled == true
        }
        XCTAssertTrue(isOn())
        let before = try files()

        reloads = 0
        manager.onDependentResolution = { _ in asked += 1; return nil }
        await viewModel.turnOffPack(pack.id)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(reloads, 0)
        XCTAssertTrue(isOn())
        XCTAssertEqual(try files(), before)
        XCTAssertNil(viewModel.toastMessage, "Cancel is the person's own choice.")
        XCTAssertNil(viewModel.ruleFailure)

        asked = 0
        manager.onDependentResolution = { _ in asked += 1; return .disableAnyway }
        disposition = .rejected
        await viewModel.turnOffPack(pack.id)
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(isOn())
        XCTAssertEqual(try files(), before)
        XCTAssertNotNil(viewModel.ruleFailure, "A refusal is shown.")

        disposition = .applied
        await viewModel.turnOffPack(pack.id)
        XCTAssertFalse(isOn())
    }

    /// With a damaged list of installed packs, a pack can be turned off but not on.
    func testADamagedPackListStillLetsAPackBeTurnedOff() async throws {
        let runtime = RuntimeCoordinator(injectedConfigurationService: manager.configurationService,
                                         injectedRuleCollectionsManager: manager)
        let viewModel = KanataViewModel(manager: runtime)
        manager.onRulesChanged = { Self.reload(.applied) }
        let pack = PackRegistry.capsLockToEscape
        let id = try XCTUnwrap(pack.associatedCollectionID)
        func isOn() -> Bool {
            manager.ruleCollections.first { $0.id == id }?.isEnabled == true
        }
        let turnedOn = await viewModel.turnOnPack(pack)
        XCTAssertEqual(turnedOn, .done)
        XCTAssertTrue(isOn())
        let list = directory.appendingPathComponent("installed-packs.json")
        let damaged = Data("damaged".utf8)
        try damaged.write(to: list)

        await viewModel.turnOffPack(pack.id)
        XCTAssertFalse(isOn())
        XCTAssertNil(viewModel.toastMessage)

        let again = await viewModel.turnOnPack(pack)
        XCTAssertNil(again)
        XCTAssertFalse(isOn())
        XCTAssertNotNil(viewModel.toastMessage)
        XCTAssertEqual(try Data(contentsOf: list), damaged)
    }

    /// The pack's page looked at the list first, and a system pack could not be turned off at all.
    func testADamagedPackListLeavesEveryPackAWayOffFromItsPage() async throws {
        let installer = PackInstaller(applyManagedDefault: { true }, restoreManagedDefaults: { _ in true })
        manager.onRulesChanged = { Self.reload(.applied) }
        let tracker = manager.installedPackTracker
        let list = directory.appendingPathComponent("installed-packs.json")
        for pack in [PackRegistry.capsLockToEscape, PackRegistry.vallackSystem] {
            try? FileManager.default.removeItem(at: list)
            _ = try await installer.install(pack, managedDefaultPolicy: .useRecommended, manager: manager, installedPackTracker: tracker)
            let damaged = Data("damaged".utf8)
            try damaged.write(to: list)

            let shownOn = try await installer.reconcileInstallRecord(for: pack, manager: manager, installedPackTracker: tracker)
            XCTAssertNotNil(shownOn, "The page shows \(pack.name) as on.")
            _ = try await installer.recordingChange(
                to: pack.id, turningOff: true, manager: manager, installedPackTracker: tracker
            ) { [manager] permit in
                try await installer.uninstall(packID: pack.id, manager: manager!, installedPackTracker: tracker, mutationPermit: permit)
            }
            XCTAssertEqual(manager.ruleCollections.first { $0.id == pack.associatedCollectionID }?.isEnabled, false, pack.name)
            let shownOff = try await installer.reconcileInstallRecord(for: pack, manager: manager, installedPackTracker: tracker)
            XCTAssertNil(shownOff, pack.name)
            XCTAssertEqual(try Data(contentsOf: list), damaged)
        }
    }

    /// The settings a pack replaced are kept with its record. After a relaunch a damaged list has none, and
    /// turning the pack off said nothing about them.
    func testTurningAPackOffSaysWhenItsOldSettingsAreLost() async throws {
        let installer = PackInstaller(applyManagedDefault: { true }, restoreManagedDefaults: { _ in true })
        manager.onRulesChanged = { Self.reload(.applied) }
        let pack = PackRegistry.vallackSystem
        let list = directory.appendingPathComponent("installed-packs.json")
        for (damaged, warnings) in [(false, 0), (true, 1)] {
            _ = try await installer.install(pack, managedDefaultPolicy: .useRecommended, manager: manager,
                                            installedPackTracker: InstalledPackTracker(fileURL: list))
            if damaged { try Data("damaged".utf8).write(to: list) }
            var said: [String] = []
            manager.onWarning = { said.append($0) }
            try await installer.uninstall(packID: pack.id, manager: manager, installedPackTracker: InstalledPackTracker(fileURL: list))
            XCTAssertEqual(said.filter { $0.contains(pack.name) }.count, warnings, "\(said)")
            XCTAssertEqual(manager.ruleCollections.first { $0.id == pack.associatedCollectionID }?.isEnabled, false)
        }
    }

    /// Keystroke History's switch went back with no message.
    func testAPackWithoutRulesSaysWhyItCouldNotBeSwitched() async throws {
        let runtime = RuntimeCoordinator(injectedConfigurationService: manager.configurationService,
                                         injectedRuleCollectionsManager: manager)
        let viewModel = KanataViewModel(manager: runtime)
        let pack = PackRegistry.keystrokeHistory
        let turnedOn = await viewModel.turnOnPack(pack)
        XCTAssertEqual(turnedOn, .done)
        try Data("damaged".utf8).write(to: directory.appendingPathComponent("installed-packs.json"))
        await viewModel.turnOffPack(pack.id)
        XCTAssertEqual(viewModel.toastMessage?.contains("will be off when you reopen KeyPath"), true, viewModel.toastMessage ?? "nothing")

        try LintScanner.assertNone(
            [#"\bsetVisualPackEnabled\("#], in: ["Sources/KeyPathAppKit"],
            except: ["PackInstaller.swift", "PackInstaller+Undo.swift"],
            planted: ["try await PackInstaller.shared.setVisualPackEnabled(pack, enabled: on, manager: manager)"],
            "Use turnOnPack and turnOffPack, which show a refusal."
        )
    }

    /// Turning off one collection must not strand another that uses the same layer key.
    func testALayerKeepsItsKeyWhenTheCollectionSharingItIsTurnedOff() async throws {
        let shared = ["f17", "f18"].map {
            RuleCollection(
                name: $0, summary: "", category: .custom, mappings: [KeyMapping(input: $0, action: .keystroke(key: "a"))],
                targetLayer: .custom("work"), momentaryActivator: MomentaryActivator(input: "f16", targetLayer: .custom("work"))
            )
        }
        for collection in shared {
            let added = await manager.addCollection(collection)
            XCTAssertTrue(added)
        }
        await manager.toggleCollection(id: shared[0].id, isEnabled: false)
        let saved = try await manager.ruleCollectionStore.loadForMutation().first { $0.id == shared[1].id }
        XCTAssertEqual(saved?.momentaryActivator, shared[1].momentaryActivator)
        let config = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(config.contains("layer_work_f16"))
    }

    /// The Neovim reference shares Vim's keys and never reaches the config. Turning it on deleted most of it.
    func testTurningOnNeovimKeepsEveryRuleOfBothCollections() async throws {
        let ids = [RuleCollectionIdentifier.vimNavigation, RuleCollectionIdentifier.neovimTerminal]
        let before = ids.map { id in manager.ruleCollections.first { $0.id == id }?.mappings ?? [] }
        XCTAssertFalse(Set(before[0].map(\.input)).isDisjoint(with: before[1].map(\.input)))
        for id in ids {
            await manager.toggleCollection(id: id, isEnabled: true)
        }
        let saved = try await manager.ruleCollectionStore.loadForMutation()
        for (id, mappings) in zip(ids, before) {
            let collection = saved.first { $0.id == id }
            XCTAssertEqual(collection?.isEnabled, true)
            XCTAssertEqual(collection?.mappings, mappings)
        }
    }

    /// The command line can save two collections that want one key. Opening KeyPath deleted
    /// the second one's rule without a word.
    func testAClashInTheSavedRulesIsReportedAndNothingIsDeleted() async throws {
        let clashing = ["a", "b"].map {
            RuleCollection(name: "Wants f17 \($0)", summary: "", category: .custom,
                           mappings: [KeyMapping(input: "f17", action: .keystroke(key: $0))])
        }
        let stored = manager.ruleCollections + clashing
        try await manager.ruleCollectionStore.saveCollections(stored)
        var messages: [String] = []
        manager.onError = { messages.append($0) }
        await manager.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true)
        let after = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(after.suffix(2).map(\.mappings), clashing.map(\.mappings))
        // Turning one off settles it, and the other still works.
        await manager.toggleCollection(id: clashing[0].id, isEnabled: false)
        let settled = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(settled.suffix(2).map(\.isEnabled), [false, true], "\(messages)")
        XCTAssertEqual(settled.suffix(2).map(\.mappings), clashing.map(\.mappings))
    }

    /// Settling a clash must not become a way to overwrite a file someone edited.
    func testAClashDoesNotLetASaveReplaceAnEditedConfig() async throws {
        let clashing = ["a", "b"].map {
            RuleCollection(name: $0, summary: "", category: .custom, mappings: [KeyMapping(input: "f17", action: .keystroke(key: $0))])
        }
        try await manager.ruleCollectionStore.saveCollections(manager.ruleCollections + clashing)
        let config = directory.appendingPathComponent("keypath.kbd")
        var messages: [String] = []
        manager.onError = { messages.append($0) }
        let edited = try String(contentsOf: config, encoding: .utf8).replacingOccurrences(of: "(deflayer base", with: ";; mine\n(deflayer base")
        try edited.write(to: config, atomically: true, encoding: .utf8)
        await manager.toggleCollection(id: clashing[0].id, isEnabled: false)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), edited)
        let saved = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(saved.suffix(2).map(\.isEnabled), [true, true])
        XCTAssertTrue(messages.last?.contains("Your configuration was preserved") == true, "\(messages)")
    }

    /// The question holds the configuration, and remapping starts only once it is free.
    func testLaunchReportsAClashWithoutWaitingForAnAnswer() async throws {
        let clashing = ["a", "b"].map {
            RuleCollection(name: $0, summary: "", category: .custom, mappings: [KeyMapping(input: "f17", action: .keystroke(key: $0))])
        }
        try await manager.ruleCollectionStore.saveCollections(manager.ruleCollections + clashing)
        let config = directory.appendingPathComponent("keypath.kbd")
        let before = try String(contentsOf: config, encoding: .utf8)
        var messages: [String] = [], questions = 0
        manager.onError = { messages.append($0) }
        manager.onMappingConflictResolution = { _ in questions += 1; return clashing[1].id }
        await manager.bootstrap()
        XCTAssertEqual(questions, 0)
        XCTAssertTrue(messages.contains { $0.contains("f17") && $0.contains("last working setup stays in use") }, "\(messages)")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), before, "The last working configuration stays")

        // The next change asks, and keeps both groups' rules.
        await manager.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true)
        XCTAssertEqual(questions, 1)
        let saved = try await manager.ruleCollectionStore.loadForMutation().filter { item in clashing.contains { $0.id == item.id } }
        XCTAssertEqual(saved.map(\.isEnabled), [true, false])
        XCTAssertEqual(saved.map(\.mappings), clashing.map(\.mappings))
    }

    func testALayoutTurnedOffToSettleAClashStaysOff() async throws {
        KeymapPreferences.save("colemak-dh", includePunctuation: false, to: layoutPreferences)
        var layout = try XCTUnwrap(KeymapMappingGenerator.generateCollection(for: "colemak-dh", includePunctuation: false))
        for isEnabled in [true, false] {
            layout.isEnabled = isEnabled
            try await manager.ruleCollectionStore.saveCollections([layout] + manager.ruleCollections.filter { $0.id != layout.id })
            await manager.bootstrap()
            XCTAssertEqual(manager.ruleCollections.first { $0.id == layout.id }?.isEnabled, isEnabled)
            XCTAssertEqual(manager.activeKeymapId, isEnabled ? "colemak-dh" : LogicalKeymap.defaultId)
        }
    }

    /// A restored backup can be older than the chosen layout.
    func testALayoutTheSavedRulesLackIsAskedAboutAndNeverDropped() async throws {
        KeymapPreferences.save("colemak-dh", includePunctuation: false, to: layoutPreferences)
        let rule = CustomRule(input: "e", action: .keystroke(key: "f19"))
        try await manager.customRulesStore.saveRules([rule])
        var questions = 0
        manager.onMappingConflictResolution = { context in
            questions += 1
            XCTAssertTrue(context.options.contains { $0.id == RuleCollectionIdentifier.keymapLayout })
            return RuleCollectionIdentifier.keymapLayout
        }
        await manager.bootstrap()
        XCTAssertEqual(questions, 0)
        XCTAssertEqual(manager.activeKeymapId, "colemak-dh")

        await manager.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true)
        XCTAssertEqual(questions, 1, "The change must not quietly save without the layout")
        // Turned off, so nothing still shows it as chosen and picking it again works.
        XCTAssertEqual(manager.activeKeymapId, LogicalKeymap.defaultId)
        XCTAssertEqual(KeymapPreferences.savedLayout(in: layoutPreferences), LogicalKeymap.defaultId)
        let rules = try await manager.customRulesStore.loadForMutation()
        XCTAssertEqual(rules.map(\.isEnabled), [true])
    }

    private func assertLayout(_ id: String, punctuation: Bool = false, _ when: String, line: UInt = #line) async throws {
        XCTAssertEqual(manager.activeKeymapId, id, when, line: line)
        XCTAssertEqual(manager.keymapIncludesPunctuation, punctuation, when, line: line)
        XCTAssertEqual(KeymapPreferences.savedLayout(in: layoutPreferences), id, "The picker, \(when)", line: line)
        XCTAssertEqual(KeymapPreferences.includePunctuation(for: id, userDefaults: layoutPreferences), punctuation, when, line: line)
        let saved = try await manager.ruleCollectionStore.loadForMutation()
            .first { $0.id == RuleCollectionIdentifier.keymapLayout && $0.isEnabled }
        XCTAssertEqual(saved.flatMap(KeymapMappingGenerator.layout)?.id ?? LogicalKeymap.defaultId, id, "The saved rules, \(when)", line: line)
    }

    private func pick(_ id: String, punctuation: Bool = false) async {
        await manager.setActiveKeymap(id, includePunctuation: punctuation)
    }

    /// A command once read its own settings here, and wrote every file for a US keyboard.
    func testTheFileIsWrittenForTheKeyboardTheAppShows() async throws {
        let vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation })
        for (layout, hasISOKey) in [("macbook-us", false), ("macbook-iso", true)] {
            layoutPreferences.set(layout, forKey: LayoutPreferences.layoutIdKey)
            var collection = vim
            collection.isEnabled = true
            let content = try await manager.configurationService.generateConfiguration(
                ruleCollections: [collection], preferenceDefaults: layoutPreferences
            ).content
            XCTAssertEqual(content.contains("nubs"), hasISOKey, layout)
        }
    }

    func testEverySavedLayoutIsRecognised() {
        for keymap in LogicalKeymap.all {
            for includes in [false, true] {
                guard let collection = KeymapMappingGenerator.generateCollection(for: keymap.id, includePunctuation: includes) else { continue }
                let found = KeymapMappingGenerator.layout(of: collection)
                XCTAssertEqual(found?.id, keymap.id)
                XCTAssertTrue(found?.includesPunctuation == nil || found?.includesPunctuation == includes, keymap.id)
            }
        }
        let dvorak = KeymapMappingGenerator.generateCollection(for: "dvorak", includePunctuation: true)
        XCTAssertEqual(dvorak.flatMap(KeymapMappingGenerator.layout)?.includesPunctuation, true)
    }

    func testUndoingARemapBringsBackTheLayoutAndItsChoice() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("dvorak", punctuation: true)
        try await assertLayout("dvorak", punctuation: true, "after picking it")
        let saved = await manager.saveRemap(CustomRule(input: "e", action: .keystroke(key: "f19")))
        XCTAssertTrue(saved.saved)
        try await assertLayout(LogicalKeymap.defaultId, "after a rule took its key")
        let undone = try await manager.undoRemap(XCTUnwrap(saved.undo))
        XCTAssertTrue(undone)
        try await assertLayout("dvorak", punctuation: true, "after Undo")
    }

    private func turnOnHomeRowMods(turningOff collections: Set<UUID> = [], rules: Set<UUID> = []) async throws -> PackChange {
        let manager = manager!
        return try await PackInstaller.shared.recordingChange(
            to: PackRegistry.homeRowMods.id, manager: manager, installedPackTracker: manager.installedPackTracker
        ) { permit in
            _ = try await PackInstaller.shared.install(
                PackRegistry.homeRowMods, manager: manager, installedPackTracker: manager.installedPackTracker, mutationPermit: permit,
                admission: .confirmed(disablingCollections: collections, disablingRules: rules, removingPacks: [], skippingBindings: [])
            )
        }
    }

    private func undo(_ change: PackChange) async throws -> PackChange? {
        try await PackInstaller.shared.undo(change, manager: manager, installedPackTracker: manager.installedPackTracker)
    }

    private func isOn(_ id: UUID) async throws -> Bool? {
        try await manager.ruleCollectionStore.loadForMutation().first { $0.id == id }?.isEnabled
    }

    /// Undo only turned Home Row Mods off, so someone who typed in Colemak was left in QWERTY.
    func testUndoingAPackBringsBackTheLayoutAndRuleItTurnedOff() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("colemak")
        let rule = CustomRule(input: "a", action: .keystroke(key: "f19"))
        let saved = await manager.saveCustomRule(rule)
        XCTAssertTrue(saved)
        let pack = PackRegistry.homeRowMods

        let change = try await turnOnHomeRowMods(turningOff: [RuleCollectionIdentifier.keymapLayout], rules: [rule.id])
        try await assertLayout(LogicalKeymap.defaultId, "after the pack took its keys")
        XCTAssertEqual(manager.customRules.map(\.isEnabled), [false])

        let undone = try await undo(change)
        try await assertLayout("colemak", "after Undo")
        XCTAssertEqual(manager.customRules.map(\.isEnabled), [true])
        var installed = await manager.installedPackTracker.isInstalled(packID: pack.id)
        XCTAssertFalse(installed)
        var on = try await isOn(RuleCollectionIdentifier.homeRowMods)
        XCTAssertEqual(on, false)

        // Undo can itself be undone.
        let again = try await undo(XCTUnwrap(undone))
        XCTAssertNotNil(again)
        try await assertLayout(LogicalKeymap.defaultId, "after undoing the Undo")
        installed = await manager.installedPackTracker.isInstalled(packID: pack.id)
        XCTAssertTrue(installed)
        on = try await isOn(RuleCollectionIdentifier.homeRowMods)
        XCTAssertEqual(on, true)
    }

    func testUndoingAPackKeepsAnAdjustmentMadeToItSince() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("colemak")
        let change = try await turnOnHomeRowMods(turningOff: [RuleCollectionIdentifier.keymapLayout])
        let id = RuleCollectionIdentifier.homeRowMods
        let original = try XCTUnwrap(manager.ruleCollections.first { $0.id == id }?.configuration.homeRowModsConfig)
        let pair = HomeRowSetup.command.applying(to: original)
        let adjusted = await manager.changeHomeRowKeys(from: original, to: pair, enabled: true)
        XCTAssertEqual(adjusted, .saved)

        let undone = try await undo(change)
        XCTAssertNotNil(undone)
        try await assertLayout("colemak", "after Undo")
        let saved = try await manager.ruleCollectionStore.loadForMutation().first { $0.id == id }
        XCTAssertEqual(saved?.isEnabled, false)
        XCTAssertEqual(saved?.configuration.homeRowModsConfig, pair)
    }

    func testUndoingAPackNeverReplacesANewerChoice() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("colemak")
        let change = try await turnOnHomeRowMods(turningOff: [RuleCollectionIdentifier.keymapLayout])
        let off = try await PackInstaller.shared.recordingChange(
            to: PackRegistry.homeRowMods.id, manager: manager, installedPackTracker: manager.installedPackTracker
        ) { [manager] permit in
            try await PackInstaller.shared.uninstall(packID: PackRegistry.homeRowMods.id, manager: manager!,
                                                     installedPackTracker: manager!.installedPackTracker, mutationPermit: permit)
        }
        await pick("dvorak")
        let before = try files()
        let undone = try await undo(change)
        XCTAssertNil(undone)
        XCTAssertEqual(try files(), before)
        try await assertLayout("dvorak", "after a refused Undo")
        // Turning the pack back on would now clash with the newer layout.
        let clashing = try await undo(off)
        XCTAssertNil(clashing)
        XCTAssertEqual(try files(), before)
        let installed = await manager.installedPackTracker.isInstalled(packID: PackRegistry.homeRowMods.id)
        XCTAssertFalse(installed)
    }

    func testARefusedUndoLeavesThePackOn() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("colemak")
        let change = try await turnOnHomeRowMods(turningOff: [RuleCollectionIdentifier.keymapLayout])
        let before = try files()
        manager.onRulesChanged = { Self.reload(.rejected) }
        do {
            _ = try await undo(change)
            XCTFail("The engine refused it")
        } catch {}
        XCTAssertEqual(try files(), before)
        let installed = await manager.installedPackTracker.isInstalled(packID: PackRegistry.homeRowMods.id)
        XCTAssertTrue(installed)
        try await assertLayout(LogicalKeymap.defaultId, "after the engine refused")
    }

    /// Switching packs takes two saves. One Undo goes back past both, with the settings the
    /// first pack keeps for when it is turned off.
    func testUndoingASwitchBetweenPacksBringsBackTheFirst() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let first = PackRegistry.vallackSystem
        let tracker = manager.installedPackTracker
        let installer = PackInstaller.testInstaller()
        _ = try await installer.install(first, manager: manager, installedPackTracker: tracker)
        let record = await tracker.record(for: first.id)
        XCTAssertNotNil(record?.managedCollectionSnapshot)
        let collections = manager.ruleCollections

        let removal = try await installer.recordingChange(to: PackRegistry.homeRowMods.id, manager: manager, installedPackTracker: tracker) { [manager] permit in
            try await installer.uninstall(packID: first.id, manager: manager!, installedPackTracker: tracker, mutationPermit: permit)
        }
        let second = try await turnOnHomeRowMods()
        let undone = try await undo(second.following(removal))
        XCTAssertNotNil(undone)
        let restored = await tracker.allInstalled()
        XCTAssertEqual(restored, [record])
        XCTAssertEqual(manager.ruleCollections, collections)

        // A change made between the two is not part of the switch.
        XCTAssertEqual(removal.following(second), removal)
    }

    /// The page that asked for the switch can be gone by the time the new pack has a question.
    /// The first pack then stayed off, with nobody left to put it back.
    func testASwitchNobodyCanAnswerBringsBackTheFirstPack() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let first = PackRegistry.vallackSystem
        let tracker = manager.installedPackTracker
        let installer = PackInstaller.testInstaller()
        _ = try await installer.install(first, manager: manager, installedPackTracker: tracker)
        let installed = await tracker.allInstalled()
        let collections = manager.ruleCollections
        let packSwitch = PackSwitch(undo: { [manager] in
            try await installer.undo($0, manager: manager!, installedPackTracker: tracker)
        }, tellWithoutPage: { XCTFail($0) })
        try await packSwitch.madeRoom(installer.recordingChange(to: PackRegistry.homeRowMods.id, manager: manager, installedPackTracker: tracker) { [manager] permit in
            try await installer.uninstall(packID: first.id, manager: manager!, installedPackTracker: tracker, mutationPermit: permit)
        })
        let off = await tracker.allInstalled()
        XCTAssertEqual(off, [])

        packSwitch.pageClosed()
        let message = await packSwitch.ask { XCTFail("Nobody can answer.") }
        XCTAssertNil(message)
        let restored = await tracker.allInstalled()
        XCTAssertEqual(restored, installed)
        XCTAssertEqual(manager.ruleCollections, collections)
    }

    /// Each pack was turned off in a turn of its own. A save between two of them parted the two
    /// changes, and only the last pack came back.
    func testCancellingASwitchBringsBackEveryPackItReplaced() async throws {
        let tracker = manager.installedPackTracker
        let installer = PackInstaller.testInstaller()
        let replaced = [PackRegistry.vallackSystem, PackRegistry.deleteEnhancement]
        manager.onRulesChanged = { Self.reload(.applied) }
        for pack in replaced {
            _ = try await installer.install(pack, manager: manager, installedPackTracker: tracker)
        }
        let installed = await tracker.allInstalled().map(\.packID).sorted()
        XCTAssertEqual(installed, replaced.map(\.id).sorted())

        for refusesSecond in [false, true] {
            let packSwitch = PackSwitch(undo: { [manager] in
                try await installer.undo($0, manager: manager!, installedPackTracker: tracker)
            }, tellWithoutPage: { XCTFail($0) })
            var reloads = 0
            // Waits outside the switch, so that it takes a turn of its own, and is asked for while the
            // first pack is being turned off.
            let (isTurningOff, start) = AsyncStream<Void>.makeStream()
            let rule = CustomRule(input: "f13", action: .keystroke(key: refusesSecond ? "f18" : "f19"))
            let elsewhere = Task { [manager] in
                for await _ in isTurningOff {
                    _ = await manager!.saveCustomRule(rule)
                }
            }
            manager.onRulesChanged = {
                reloads += 1
                if reloads == 1 { start.yield(); start.finish() }
                return Self.reload(refusesSecond && reloads == 2 ? .rejected : .applied)
            }
            var refused = false
            do {
                try await installer.makeRoom(
                    for: PackRegistry.homeRowMods.id, turningOff: replaced.map(\.id), manager: manager,
                    installedPackTracker: tracker, madeRoom: packSwitch.madeRoom
                )
            } catch {
                refused = true
            }
            XCTAssertEqual(refused, refusesSecond)
            manager.onRulesChanged = { Self.reload(.applied) }
            await elsewhere.value
            XCTAssertTrue(manager.customRules.contains { $0.input == "f13" }, "The change made elsewhere is saved")
            let left = await tracker.allInstalled().map(\.packID)
            XCTAssertEqual(left, refusesSecond ? [PackRegistry.deleteEnhancement.id] : [])

            let message = await packSwitch.cancel()
            XCTAssertNil(message)
            let restored = await tracker.allInstalled().map(\.packID).sorted()
            XCTAssertEqual(restored, installed, "refused: \(refusesSecond)")
            XCTAssertTrue(manager.customRules.contains { $0.input == "f13" }, "The change made elsewhere stays")
        }
    }

    /// The new pack takes a turn of its own, so a change made elsewhere can come first.
    func testUndoingASwitchBringsBackThePackItReplacedAndKeepsALaterEdit() async throws {
        let tracker = manager.installedPackTracker
        let installer = PackInstaller.testInstaller()
        manager.onRulesChanged = { Self.reload(.applied) }
        _ = try await installer.install(PackRegistry.vallackSystem, manager: manager, installedPackTracker: tracker)
        let packSwitch = PackSwitch(undo: { _ in nil }, tellWithoutPage: { XCTFail($0) })
        try await installer.makeRoom(
            for: PackRegistry.deleteEnhancement.id, turningOff: [PackRegistry.vallackSystem.id], manager: manager,
            installedPackTracker: tracker, madeRoom: packSwitch.madeRoom
        )
        let saved = await manager.saveCustomRule(CustomRule(input: "f13", action: .keystroke(key: "f18")))
        XCTAssertTrue(saved)
        let added = try await installer.recordingChange(
            to: PackRegistry.deleteEnhancement.id, manager: manager, installedPackTracker: tracker
        ) { [manager] permit in
            _ = try await installer.install(PackRegistry.deleteEnhancement, manager: manager!, installedPackTracker: tracker, mutationPermit: permit)
        }
        let undone = try await installer.undo(packSwitch.finish(added), manager: manager, installedPackTracker: tracker)
        XCTAssertNotNil(undone)
        let left = await tracker.allInstalled().map(\.packID)
        XCTAssertEqual(left, [PackRegistry.vallackSystem.id])
        XCTAssertTrue(manager.customRules.contains { $0.input == "f13" }, "The change made elsewhere stays")
    }

    func testAPackThatWillNotTurnOffLeavesNothingToUndo() async throws {
        let tracker = manager.installedPackTracker
        let installer = PackInstaller.testInstaller()
        manager.onRulesChanged = { Self.reload(.applied) }
        _ = try await installer.install(PackRegistry.vallackSystem, manager: manager, installedPackTracker: tracker)
        manager.onRulesChanged = { Self.reload(.rejected) }
        do {
            try await installer.makeRoom(
                for: PackRegistry.homeRowMods.id, turningOff: [PackRegistry.vallackSystem.id], manager: manager,
                installedPackTracker: tracker, madeRoom: { _ in XCTFail("Nothing was turned off") }
            )
            XCTFail("It was refused")
        } catch {}
    }

    private func edited(_ change: PackChange, by edit: () async -> Void) async throws -> PackChange {
        let before = try await PackInstaller.shared.currentState(manager: manager, installedPackTracker: manager.installedPackTracker)
        await edit()
        let after = try await PackInstaller.shared.currentState(manager: manager, installedPackTracker: manager.installedPackTracker)
        return change.including(PackChange(packID: change.packID, before: before, after: after))
    }

    /// Choosing a key on the Leader page turns it on, then saves the key, which rewrites
    /// the keys that open other collections. Undo has to know about both saves.
    func testUndoingALeaderTurnedOnByChoosingItsKey() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let pack = try XCTUnwrap(PackRegistry.starterKit.first { $0.associatedCollectionID == RuleCollectionIdentifier.leaderKey })
        let manager = manager!
        for key in ["caps", "tab"] {
            await manager.updateCollectionOutput(id: RuleCollectionIdentifier.leaderKey, output: key)
            await manager.toggleCollection(id: RuleCollectionIdentifier.leaderKey, isEnabled: false)
            let activators = manager.ruleCollections.map(\.momentaryActivator)
            XCTAssertFalse(manager.preferencesService.leaderKeyPreference.enabled)

            var change = try await PackInstaller.shared.recordingChange(to: pack.id, manager: manager, installedPackTracker: manager.installedPackTracker) { permit in
                _ = try await PackInstaller.shared.install(pack, manager: manager, installedPackTracker: manager.installedPackTracker, mutationPermit: permit)
            }
            change = try await edited(change) { await manager.updateCollectionOutput(id: RuleCollectionIdentifier.leaderKey, output: "tab") }
            XCTAssertEqual(manager.preferencesService.leaderKeyPreference.key, "tab")
            XCTAssertTrue(manager.preferencesService.leaderKeyPreference.enabled)

            let undone = try await undo(change)
            XCTAssertNotNil(undone, "from \(key)")
            XCTAssertFalse(manager.preferencesService.leaderKeyPreference.enabled)
            XCTAssertEqual(manager.ruleCollections.map(\.momentaryActivator), activators)
            let on = try await isOn(RuleCollectionIdentifier.leaderKey)
            XCTAssertEqual(on, false)
        }
    }

    /// The save of an option can turn off a rule of its own.
    func testUndoBringsBackARuleThatAnOptionTurnedOff() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("colemak")
        let rule = CustomRule(input: "f13", action: .keystroke(key: "f19"))
        let saved = await manager.saveCustomRule(rule)
        XCTAssertTrue(saved)
        var change = try await turnOnHomeRowMods(turningOff: [RuleCollectionIdentifier.keymapLayout])
        let id = RuleCollectionIdentifier.homeRowMods
        let original = try XCTUnwrap(manager.ruleCollections.first { $0.id == id }?.configuration.homeRowModsConfig)
        let pair = HomeRowSetup.command.applying(to: original)
        for config in [pair, original, pair] {
            change = try await edited(change) {
                _ = await manager.updateHomeRowModsConfig(id: id, config: config)
                await manager.toggleCustomRule(id: rule.id, isEnabled: config != pair)
            }
        }
        XCTAssertEqual(manager.customRules.map(\.isEnabled), [false])

        let undone = try await undo(change)
        XCTAssertNotNil(undone)
        XCTAssertEqual(manager.customRules.map(\.isEnabled), [true])
        try await assertLayout("colemak", "after Undo")
        let kept = manager.ruleCollections.first { $0.id == id }
        XCTAssertEqual(kept?.isEnabled, false)
        XCTAssertEqual(kept?.configuration.homeRowModsConfig, pair, "Turning a pack off keeps its settings")
    }

    /// Something changed elsewhere between the two is not the option's doing.
    func testUndoLeavesOutAChangeMadeElsewhere() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let change = try await turnOnHomeRowMods()
        let saved = await manager.saveCustomRule(CustomRule(input: "f13", action: .keystroke(key: "f19")))
        XCTAssertTrue(saved)
        let later = try await edited(change) { _ = await manager.saveCustomRule(CustomRule(input: "f14", action: .keystroke(key: "f18"))) }
        XCTAssertEqual(later, change)
        let undone = try await undo(later)
        XCTAssertNotNil(undone)
        XCTAssertEqual(manager.customRules.map(\.input), ["f13", "f14"])
    }

    func testAPagesEditsRunOneAtATimeInOrder() async {
        let queue = PackEditQueue()
        var log: [String] = []
        func edit(_ name: String) -> Task<Void, Never> {
            Task { await queue.run { log.append("\(name) starts"); await Task.yield(); await Task.yield(); log.append("\(name) ends") } }
        }
        let first = edit("first")
        await Task.yield()
        let second = edit("second")
        await first.value
        await second.value
        XCTAssertEqual(log, ["first starts", "first ends", "second starts", "second ends"])
    }

    func testRestoringABackupRestoresItsLayout() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let backups = ConfigBackupManager(configPath: directory.appendingPathComponent("keypath.kbd").path)
        func backUp() throws -> BackupInfo {
            let before = Set(backups.getAvailableBackups().map(\.filename))
            XCTAssertTrue(backups.createPreEditBackup(generationPreferences: RuleBackupPreferences(defaults: manager.preferencesService.persistenceDefaults)))
            return try XCTUnwrap(backups.getAvailableBackups().first { !before.contains($0.filename) })
        }
        let withoutLayout = try backUp()
        await pick("dvorak", punctuation: true)
        let withDvorak = try backUp()
        await pick("colemak")

        var result = await manager.restoreConfigurationBackup(withDvorak)
        XCTAssertTrue(result.success, "\(String(describing: result.error))")
        try await assertLayout("dvorak", punctuation: true, "after restoring Dvorak")
        result = await manager.restoreConfigurationBackup(withoutLayout)
        XCTAssertTrue(result.success, "\(String(describing: result.error))")
        try await assertLayout(LogicalKeymap.defaultId, "after restoring a backup from before any layout")
    }

    /// The second pick matches the layout in use until the first one has saved.
    func testPickingALayoutAndBackDuringASaveKeepsTheLastPick() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let manager = try XCTUnwrap(manager)
        func choose(_ id: String) -> Task<Void, Never> {
            Task { @MainActor in _ = await manager.setActiveKeymap(id, includePunctuation: false, onlyIfChanged: true) }
        }
        let (saving, started) = AsyncStream.makeStream(of: Void.self)
        let (finishing, finish) = AsyncStream.makeStream(of: Void.self)
        let save = Task { @MainActor in
            await manager.withRuleMutation(failure: ()) { _ in
                started.finish()
                for await _ in finishing {}
            }
        }
        for await _ in saving {}
        // Each pick is made, and looked at, while the other save is still running.
        var picks: [Task<Void, Never>] = []
        for id in ["dvorak", LogicalKeymap.defaultId] {
            picks.append(choose(id))
            for _ in 0 ..< 20 {
                await Task.yield()
            }
        }
        finish.finish()
        await save.value
        for pick in picks {
            await pick.value
        }
        try await assertLayout(LogicalKeymap.defaultId, "after picking Dvorak and then QWERTY")
    }

    /// Runs each change while another save holds the line, in the order given.
    private func whileASaveRuns(_ changes: [@MainActor () async -> Void]) async {
        let manager = manager!
        let (saving, started) = AsyncStream.makeStream(of: Void.self)
        let (finishing, finish) = AsyncStream.makeStream(of: Void.self)
        let save = Task { @MainActor in
            await manager.withRuleMutation(failure: ()) { _ in
                started.finish()
                for await _ in finishing {}
            }
        }
        for await _ in saving {}
        var waiting: [Task<Void, Never>] = []
        let gate = manager.configurationService.operationGate
        for change in changes {
            waiting.append(Task { @MainActor in await change() })
            while await gate.placesTaken < waiting.count + 1 {
                await Task.yield()
            }
        }
        finish.finish()
        await save.value
        for change in waiting {
            await change.value
        }
    }

    /// Saving an option turns its rules on, so one still waiting would undo the switch.
    func testAnOptionWaitingOnAPackPageDoesNotTurnThePackBackOn() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        _ = try await turnOnHomeRowMods()
        let manager = try XCTUnwrap(manager)
        let id = RuleCollectionIdentifier.homeRowMods
        let saved = try XCTUnwrap(manager.ruleCollections.first { $0.id == id }?.configuration.homeRowModsConfig)
        let chosen = HomeRowSetup.command.applying(to: saved)
        XCTAssertNotEqual(chosen, saved)
        func choose() async {
            await RuleCollectionsManager.$collectionThatMustBeOn.withValue(id) { _ = await manager.updateHomeRowModsConfig(id: id, config: chosen) }
        }
        await whileASaveRuns([
            { try? await PackInstaller.shared.uninstall(packID: PackRegistry.homeRowMods.id, manager: manager, installedPackTracker: manager.installedPackTracker) },
            { await choose() }
        ])
        var on = try await isOn(id)
        XCTAssertEqual(on, false)

        await manager.toggleCollection(id: id, isEnabled: true)
        await choose()
        on = try await isOn(id)
        XCTAssertEqual(on, true)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == id }?.configuration.homeRowModsConfig, chosen)
    }

    func testWhatAnOptionNeedsWhenItHasItsTurn() {
        let rules = UUID()
        let first = PackOption(packWasOn: false, rulesWereOn: false)
        XCTAssertTrue(first.turnsPackOn(isOn: false), "the first option turns the pack on")
        XCTAssertFalse(first.turnsPackOn(isOn: true))
        XCTAssertEqual(first.rulesThatMustBeOn(rules), rules)
        let whileOn = PackOption(packWasOn: true, rulesWereOn: true)
        XCTAssertFalse(whileOn.turnsPackOn(isOn: false), "it was switched off later")
        XCTAssertEqual(whileOn.rulesThatMustBeOn(rules), rules)
        let afterAClash = PackOption(packWasOn: true, rulesWereOn: false)
        XCTAssertNil(afterAClash.rulesThatMustBeOn(rules), "the option turns the pack's rules back on")
    }

    /// Turning on a pack and the packs it needs is one change, so a switch-off made meanwhile wins.
    func testSwitchingOffWhilePacksTurnOnWins() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        let manager = try XCTUnwrap(manager)
        let pack = PackRegistry.homeRowMods
        let first = try XCTUnwrap(PackRegistry.starterKit.first { $0.associatedCollectionID == RuleCollectionIdentifier.leaderKey })
        await whileASaveRuns([
            { _ = try? await PackInstaller.shared.turnOnFromSwitch(pack, turningOnFirst: [first], manager: manager, installedPackTracker: manager.installedPackTracker) },
            { try? await PackInstaller.shared.uninstall(packID: pack.id, manager: manager, installedPackTracker: manager.installedPackTracker) }
        ])
        let on = try await isOn(RuleCollectionIdentifier.homeRowMods)
        XCTAssertEqual(on, false)
        let needed = try await isOn(RuleCollectionIdentifier.leaderKey)
        XCTAssertEqual(needed, true)
    }

    func testALayoutSetFromTheCommandLineAndTurnedOffLeavesNoOtherShown() async throws {
        manager.onRulesChanged = { Self.reload(.applied) }
        await pick("dvorak")
        let taken = RuleCollection(name: "Taken", summary: "", category: .custom, mappings: [KeyMapping(input: "j", action: .keystroke(key: "f19"))])
        manager.onMappingConflictResolution = { _ in RuleCollectionIdentifier.keymapLayout }
        try await manager.ruleCollectionStore.saveCollections(manager.ruleCollections + [taken])
        await manager.setActiveKeymap("colemak", includePunctuation: false)
        try await assertLayout(LogicalKeymap.defaultId, "after the clash was settled")
    }

    func testAnyNumberOfClashesCanBeSettledInOneChange() async throws {
        let pairs = (13 ... 20).flatMap { key in
            ["a", "b"].map {
                RuleCollection(name: "f\(key) \($0)", summary: "", category: .custom,
                               mappings: [KeyMapping(input: "f\(key)", action: .keystroke(key: $0))])
            }
        }
        try await manager.ruleCollectionStore.saveCollections(manager.ruleCollections + pairs)
        manager.onMappingConflictResolution = { $0.options.first?.id }
        await manager.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true)
        let saved = try await manager.ruleCollectionStore.loadForMutation().filter { item in pairs.contains { $0.id == item.id } }
        XCTAssertEqual(saved.count, pairs.count)
        XCTAssertEqual(saved.filter(\.isEnabled).count, pairs.count / 2)
    }

    func testARefusedKeyboardChoiceLeavesMemoryAsTheFilesAre() async throws {
        let clashing = ["a", "b"].map {
            RuleCollection(name: $0, summary: "", category: .custom, mappings: [KeyMapping(input: "f17", action: .keystroke(key: $0))])
        }
        try await manager.ruleCollectionStore.saveCollections(manager.ruleCollections + clashing)
        var questions = 0
        manager.onMappingConflictResolution = { _ in questions += 1; return clashing[1].id }
        let applied = await manager.applyDeviceSelections([]) { false }
        XCTAssertFalse(applied)
        XCTAssertEqual(questions, 1)
        let saved = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(manager.ruleCollections.map(\.isEnabled), saved.map(\.isEnabled))
    }

    func testImportNeverTurnsOnASecondShortcutForOneKey() {
        let off = LauncherMapping(key: "q", action: .openURL("a.example"), isEnabled: false)
        let on = LauncherMapping(key: "q", action: .openURL("b.example"))
        var config = LauncherGridConfig.defaultConfig
        config.mappings = [off, on]
        XCTAssertEqual(config.addImported([LauncherMapping(key: "q", action: off.action)]), [])
        XCTAssertEqual(config.mappings, [off, on])
    }

    func testAChordRepeatedInOneGroupDoesNotClashWithItself() {
        let chord = { KeyMapping(input: "lsft a", action: .keystroke(key: "b")) }
        let group = RuleCollection(name: "Chords", summary: "", category: .custom, mappings: [chord(), chord()])
        XCTAssertTrue(AdmissionEngine.mappingConflicts(in: [group]).isEmpty)
        let other = RuleCollection(name: "Other", summary: "", category: .custom, mappings: [chord()])
        XCTAssertEqual(AdmissionEngine.mappingConflicts(in: [group, other]).count, 1)
    }

    func testImportedLaunchersLeaveUsedKeysAloneAndSaySo() async {
        let launcher = { [manager] in
            manager?.ruleCollections.first { $0.id == RuleCollectionIdentifier.launcher }?.configuration.launcherGridConfig?.mappings ?? []
        }
        let kept = LauncherMapping(key: "semicolon", action: .openURL("kept.example"), isEnabled: false)
        let prepared = await manager.editLauncherConfiguration { $0.mappings = [kept] }
        XCTAssertTrue(prepared)
        let clash = LauncherMapping(key: ";", action: .openURL("clash.example"))
        let new = LauncherMapping(key: "q", action: .openURL("new.example"))
        let twin = LauncherMapping(key: "Q", action: .openURL("twin.example"))

        let first = await manager.importLaunchers([clash, new, twin])
        XCTAssertEqual(launcher(), [kept, new])
        XCTAssertTrue(first.saved)
        XCTAssertTrue(first.notice?.contains("clash.example") == true && first.notice?.contains("twin.example") == true, first.notice ?? "nil")

        // Importing what is already there adds nothing, and turns it on.
        let again = await manager.importLaunchers([new, LauncherMapping(key: ";", action: kept.action)])
        XCTAssertTrue(again.saved)
        XCTAssertNil(again.notice)
        XCTAssertEqual(launcher().map(\.id), [kept.id, new.id])
        XCTAssertEqual(launcher().map(\.isEnabled), [true, true])
    }

    private func persistFixture() async throws {
        try await manager.configurationService.saveRuleState(ruleCollections: manager.ruleCollections, customRules: manager.customRules,
                                                             collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore)
    }

    private func files() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: ["keypath.kbd", "RuleCollections.json", "CustomRules.json"].map {
            try ($0, Data(contentsOf: directory.appendingPathComponent($0)))
        })
    }

    private static func reload(_ disposition: ReloadDisposition) -> ReloadResult {
        ReloadResult(success: disposition == .applied, response: nil, errorMessage: "injected \(disposition)", disposition: disposition)
    }

    private func assertRejectedMutationRestores(_ mutate: @MainActor () async -> Void) async throws {
        let before = try files()
        let snapshot = manager.snapshotRuleState()
        var reloads = 0
        var errors: [String] = []
        manager.onError = { errors.append($0) }
        manager.onRulesChanged = {
            reloads += 1
            if reloads == 2 {
                do {
                    let restored = try self.files()
                    XCTAssertEqual(restored, before)
                } catch { XCTFail("Could not read restored files: \(error)") }
            }
            return Self.reload(reloads == 1 ? .rejected : .applied)
        }
        await mutate()
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(manager.ruleCollections, snapshot.collections)
        XCTAssertEqual(manager.customRules, snapshot.customRules)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors.first?.contains("Could not save") == true)
    }

    func testRejectedTapPickerRestoresOutputAndEnabledState() async throws {
        let id = UUID()
        manager.ruleCollections.append(RuleCollection(
            id: id, name: "Tap picker", summary: "", category: .custom, mappings: [], isEnabled: false,
            configuration: .tapHoldPicker(TapHoldPickerConfig(inputKey: "f13", tapOptions: [], holdOptions: [],
                                                              selectedTapOutput: "f13", selectedHoldOutput: "lctl"))
        ))
        try await persistFixture()
        try await assertRejectedMutationRestores {
            await self.manager.updateCollectionTapOutput(id: id, tapOutput: "esc")
        }
    }

    func testRejectedSequenceSettingsDoNotReportNewlyEnabled() async throws {
        try await assertRejectedMutationRestores {
            let enabled = await self.manager.updateSequencesConfig(id: RuleCollectionIdentifier.sequences, config: SequencesConfig(globalTimeout: 900))
            XCTAssertFalse(enabled)
        }
    }

    func testRejectedHomeRowSettingsRestorePrerequisitesAndCandidate() async throws {
        manager.ruleCollections.append(RuleCollection(
            id: UUID(), name: "Supported Function", summary: "", category: .custom,
            mappings: [KeyMapping(input: "q", action: .keystroke(key: "f1"))],
            isEnabled: false, targetLayer: .custom("test_fun")
        ))
        try await persistFixture()
        manager.onPrerequisiteResolution = { _ in .enableRequiredProvidersAndApply }
        try await assertRejectedMutationRestores {
            let enabled = await self.manager.updateHomeRowLayerTogglesConfig(
                id: RuleCollectionIdentifier.homeRowLayerToggles,
                config: HomeRowLayerTogglesConfig(layerAssignments: ["a": "test_fun"])
            )
            XCTAssertFalse(enabled)
        }
    }

    func testPendingAutoShiftSettingPreservesDisabledState() async throws {
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.pending) }
        let newlyEnabled = await manager.updateAutoShiftSymbolsConfig(id: RuleCollectionIdentifier.autoShiftSymbols,
                                                                      config: AutoShiftSymbolsConfig(timeoutMs: 280))
        XCTAssertFalse(newlyEnabled)
        XCTAssertEqual(reloads, 1)
        let stored = await manager.ruleCollectionStore.loadCollections()
        let collection = try XCTUnwrap(stored.first { $0.id == RuleCollectionIdentifier.autoShiftSymbols })
        XCTAssertFalse(collection.isEnabled)
        guard case let .autoShiftSymbols(config) = collection.configuration else { return XCTFail("Wrong configuration") }
        XCTAssertEqual(config.timeoutMs, 280)
    }

    func testPendingCatalogFallbackReportsNewlyEnabledOnlyAfterCommit() async throws {
        manager.ruleCollections.removeAll { $0.id == RuleCollectionIdentifier.sequences }
        try await persistFixture()
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.pending) }
        let enabled = await manager.updateSequencesConfig(id: RuleCollectionIdentifier.sequences, config: SequencesConfig(globalTimeout: 900))
        XCTAssertTrue(enabled)
        XCTAssertEqual(reloads, 1)
        let stored = await manager.ruleCollectionStore.loadCollections()
        let collection = try XCTUnwrap(stored.first { $0.id == RuleCollectionIdentifier.sequences })
        XCTAssertTrue(collection.isEnabled)
        guard case let .sequences(config) = collection.configuration else { return XCTFail("Wrong configuration") }
        XCTAssertEqual(config.globalTimeout, 900)
    }

    func testInterruptedRecoveryPrecedesSettingSnapshot() async throws {
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            _ = try await service.stageRuleState(ruleCollections: [], customRules: [],
                                                 collectionStore: self.manager.ruleCollectionStore, customStore: self.manager.customRulesStore, mutationPermit: permit)
        }
        manager.ruleCollections = []
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.applied) }
        let enabled = await manager.updateAutoShiftSymbolsConfig(id: RuleCollectionIdentifier.autoShiftSymbols,
                                                                 config: AutoShiftSymbolsConfig(timeoutMs: 280))
        XCTAssertFalse(enabled, "Read the restored disabled collection, not catalog fallback")
        XCTAssertEqual(reloads, 2, "One recovery and one edit")
        XCTAssertFalse(try XCTUnwrap(manager.ruleCollections.first { $0.id == RuleCollectionIdentifier.autoShiftSymbols }).isEnabled)
    }

    func testSelectKeysBeforeInstallAndRestoreAfterReopening() async throws {
        let id = RuleCollectionIdentifier.homeRowMods
        let original = try XCTUnwrap(manager.ruleCollections.first { $0.id == id }?.configuration.homeRowModsConfig)
        let pair = HomeRowSetup.command.applying(to: original)
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.applied) }
        let prepared = await manager.changeHomeRowKeys(from: original, to: pair, enabled: false)
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(reloads, 0)
        let store = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let saved = await store.loadCollections()
        let disabled = try XCTUnwrap(saved.first { $0.id == id })
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertEqual(disabled.configuration.homeRowModsConfig, pair)

        _ = try await PackInstaller().install(PackRegistry.homeRowMods, manager: manager,
                                              installedPackTracker: manager.installedPackTracker, admission: .checked)
        let installed = await store.loadCollections()
        XCTAssertEqual(installed.first { $0.id == id && $0.isEnabled }?.configuration.homeRowModsConfig, pair)
        let racingInstall = await manager.changeHomeRowKeys(from: pair, to: original, enabled: false)
        XCTAssertEqual(racingInstall, .unavailable)
        let expanded = await manager.changeHomeRowKeys(from: pair, to: original, enabled: true)
        XCTAssertEqual(expanded, .saved)
        let stale = await manager.changeHomeRowKeys(from: pair, to: HomeRowSetup.shortcuts.applying(to: original), enabled: true)
        XCTAssertEqual(stale, .unavailable)
        let restored = await manager.changeHomeRowKeys(from: original, to: pair, enabled: true)
        XCTAssertEqual(restored, .saved)
        let reopened = await store.loadCollections()
        XCTAssertEqual(reopened.first { $0.id == id && $0.isEnabled }?.configuration.homeRowModsConfig, pair)
    }

    func testSetupRejectsConflictAndManagedOrUnreadableOwnership() async throws {
        let id = RuleCollectionIdentifier.homeRowMods
        let index = try XCTUnwrap(manager.ruleCollections.firstIndex { $0.id == id })
        let original = HomeRowModsConfig()
        let pair = HomeRowSetup.command.applying(to: original)
        manager.ruleCollections[index].configuration = .homeRowMods(pair)
        manager.ruleCollections[index].isEnabled = true
        manager.customRules = [manager.makeCustomRule(input: "a", output: "b")]
        try await persistFixture()
        let before = try files()
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.applied) }
        let blocked = await manager.changeHomeRowKeys(from: pair, to: original, enabled: true)
        guard case .conflict = blocked else { return XCTFail("Expected A conflict, got \(blocked)") }
        let six = HomeRowSetup.shortcuts.applying(to: pair)
        let pack = PackRegistry.vallackSystem
        try await manager.installedPackTracker.upsert(.init(packID: pack.id, version: pack.version))
        let managed = await manager.changeHomeRowKeys(from: pair, to: six, enabled: true)
        XCTAssertEqual(managed, .unavailable)
        try Data("invalid".utf8).write(to: directory.appendingPathComponent("installed-packs.json"))
        let unreadable = await manager.changeHomeRowKeys(from: pair, to: six, enabled: true)
        XCTAssertEqual(unreadable, .unavailable)
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(reloads, 0)
    }

    func testTuningRejectsStaleOrDisabledHomeRowMods() async throws {
        let id = RuleCollectionIdentifier.homeRowMods
        let index = try XCTUnwrap(manager.ruleCollections.firstIndex { $0.id == id })
        let original = HomeRowModsConfig()
        var next = original
        next.oppositeHandMode = .release
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.applied) }
        for enabled in [false, true] {
            var current = original
            if enabled { current.timing.holdDelay = 240 }
            manager.ruleCollections[index].isEnabled = enabled
            manager.ruleCollections[index].configuration = .homeRowMods(current)
            try await persistFixture()
            _ = await manager.updateHomeRowModsConfig(id: id, config: next, expected: original)
            let live = try XCTUnwrap(manager.ruleCollections.first { $0.id == id })
            XCTAssertEqual(live.isEnabled, enabled)
            XCTAssertEqual(live.configuration.homeRowModsConfig, current)
            XCTAssertEqual(reloads, 0)
        }
    }

    func testPrerequisiteSaveRecoversOnceBeforeReadingEnabledState() async throws {
        let id = RuleCollectionIdentifier.homeRowMods
        let index = try XCTUnwrap(manager.ruleCollections.firstIndex { $0.id == id })
        manager.ruleCollections[index].isEnabled = true
        try await persistFixture()
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            _ = try await service.stageRuleState(ruleCollections: [], customRules: [],
                                                 collectionStore: self.manager.ruleCollectionStore, customStore: self.manager.customRulesStore, mutationPermit: permit)
        }
        manager.ruleCollections = []
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return Self.reload(.applied) }
        let newlyEnabled = await manager.updateHomeRowModsConfig(id: id, config: HomeRowModsConfig())
        XCTAssertFalse(newlyEnabled, "The recovered collection was already enabled")
        XCTAssertEqual(reloads, 2, "One recovery and one edit despite both admission checks")
        XCTAssertTrue(try XCTUnwrap(manager.ruleCollections.first { $0.id == id }).isEnabled)
    }

    // MARK: - Every change that fails says so

    private typealias ID = RuleCollectionIdentifier

    /// Every way a person can change their rules. A new one belongs here.
    private var everyChange: [(name: String, make: @MainActor (RuleCollectionsManager) async -> Void)] {
        let rule = CustomRule(input: "f16", action: .keystroke(key: "b"))
        let spare = RuleCollection(
            id: UUID(), name: "Spare", summary: "", category: .custom,
            mappings: [KeyMapping(input: "f17", action: .keystroke(key: "c"))]
        )
        return [
            ("turn on", { await $0.toggleCollection(id: ID.numpadLayer, isEnabled: true) }),
            ("turn off", { await $0.toggleCollection(id: ID.capsLockRemap, isEnabled: false) }),
            ("turn on several", { await $0.batchEnableCollections(ids: [ID.numpadLayer]) }),
            ("add rules", { await $0.addCollection(spare) }),
            ("remove rules", { await $0.removeCollection(id: ID.capsLockRemap) }),
            ("replace rules", { await $0.replaceCollections([spare]) }),
            ("add a layer", { _ = await $0.createLayer("gaming") }),
            ("remove a layer", { await $0.removeLayer("work") }),
            ("choose a key", { await $0.updateCollectionOutput(id: ID.leaderKey, output: "tab") }),
            ("choose a tap", { await $0.updateCollectionTapOutput(id: ID.capsLockRemap, tapOutput: "f18") }),
            ("choose a hold", { await $0.updateCollectionHoldOutput(id: ID.capsLockRemap, holdOutput: "lctl") }),
            ("choose a layer preset", { await $0.updateCollectionLayerPreset(id: ID.symbolLayer, presetId: "paired") }),
            ("window keys", { await $0.updateWindowKeyConvention(id: ID.windowSnapping, convention: .vim) }),
            ("window activation", { _ = await $0.updateWindowSnappingActivationMode(id: ID.windowSnapping, mode: .quickLauncher) }),
            ("function keys", { await $0.updateFunctionKeyMode(id: ID.macFunctionKeys, mode: .function) }),
            ("home row mods", { await $0.updateHomeRowModsConfig(id: ID.homeRowMods, config: HomeRowModsConfig(enabledKeys: ["d", "k"])) }),
            ("home row keys", { manager in
                guard let config = manager.ruleCollections.first(where: { $0.id == ID.homeRowMods })?.configuration.homeRowModsConfig else { return }
                _ = await manager.changeHomeRowKeys(from: config, to: HomeRowSetup.command.applying(to: config), enabled: true)
            }),
            ("home row layers", { await $0.updateHomeRowLayerTogglesConfig(id: ID.homeRowLayerToggles, config: HomeRowLayerTogglesConfig(layerAssignments: [:])) }),
            ("chords", { await $0.updateChordGroupsConfig(id: ID.chordGroups, config: .benVallackPreset) }),
            ("sequences", { await $0.updateSequencesConfig(id: ID.sequences, config: SequencesConfig(globalTimeout: 900)) }),
            ("launcher", { await $0.updateLauncherConfig(id: ID.launcher, config: LauncherGridConfig(activationMode: .leaderSequence, mappings: [])) }),
            ("launcher drawer", { await $0.editLauncherConfiguration { $0.hasSeenWelcome.toggle() } }),
            ("auto shift", { await $0.updateAutoShiftSymbolsConfig(id: ID.autoShiftSymbols, config: AutoShiftSymbolsConfig(timeoutMs: 280)) }),
            ("key repeat", { await $0.updateKeyRepeatControlConfig(id: ID.keyRepeatControl, config: KeyRepeatControlConfig(globalDelayMs: 333)) }),
            ("leader key", { await $0.updateLeaderKey("tab") }),
            ("keyboard layout", { await $0.setActiveKeymap("dvorak", includePunctuation: true) }),
            ("Caps Word", { _ = await $0.editCapsWord(.timeout(7000)) }),
            ("Leader Key", { await $0.applyShortcutListGenerationInput(
                ShortcutListGenerationInput(triggerMode: .holdToShow, holdDelayPreset: .short, customHoldDelayMs: 200)
            ) }),
            ("keyboards", { manager in
                let selection = DeviceSelection(hash: "0x1", productKey: "Test", isEnabled: true, lastSeen: .distantPast)
                await manager.applyDeviceSelections([selection]) { await manager.onRulesChanged?().success ?? false }
            }),
            ("add a rule", { await $0.saveCustomRule(rule) }),
            ("add a rule in the Mapper", { _ = await $0.saveRemap(rule) }),
            ("turn off a rule", { await $0.toggleCustomRule(id: $0.customRules[0].id, isEnabled: false) }),
            ("remove a rule", { _ = await $0.removeCustomRule(id: $0.customRules[0].id) }),
            ("swap keys", { _ = await $0.editAssignments(.swap("f15", "f14"), layer: .base) })
        ]
    }

    func testEveryChangeThatFailsSaysSoOnceAndLeavesTheSetupAlone() async throws {
        let on: Set = [ID.capsLockRemap, ID.leaderKey, ID.windowSnapping, ID.homeRowMods]
        for index in manager.ruleCollections.indices {
            manager.ruleCollections[index].isEnabled = on.contains(manager.ruleCollections[index].id)
        }
        manager.ruleCollections.append(RuleCollection(
            name: "Work", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: "a"))],
            targetLayer: .custom("work")
        ))
        manager.customRules = ["f14", "f15"].map {
            CustomRule(input: $0, action: .keystroke(key: "a"), createdAt: Date(timeIntervalSince1970: 0))
        }
        manager.onPrerequisiteSetup = nil
        manager.onPrerequisiteResolution = { _ in .enableRequiredProvidersAndApply }
        manager.onDependentResolution = { _ in .disableAnyway }
        manager.onConflictResolution = { _ in .keepNew }
        try await persistFixture()
        let before = try files()
        let snapshot = manager.snapshotRuleState()
        let leader = manager.preferencesService.leaderKeyPreference
        let directory = try XCTUnwrap(directory)

        for change in everyChange {
            for cannotWrite in [false, true] {
                let label = "\(change.name), \(cannotWrite ? "folder can't be written" : "engine refuses")"
                var errors: [String] = []
                var reloads = 0
                manager.onError = { errors.append($0) }
                manager.onRulesChanged = {
                    reloads += 1
                    return Self.reload(reloads == 1 ? .rejected : .applied)
                }
                if cannotWrite { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path) }
                await change.make(manager)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

                XCTAssertEqual(errors.count, 1, "\(label): \(errors)")
                XCTAssertEqual(try files(), before, label)
                XCTAssertEqual(manager.ruleCollections, snapshot.collections, label)
                XCTAssertEqual(manager.customRules, snapshot.customRules, label)
                XCTAssertEqual(manager.preferencesService.leaderKeyPreference, leader, label)
            }
        }
    }
}
