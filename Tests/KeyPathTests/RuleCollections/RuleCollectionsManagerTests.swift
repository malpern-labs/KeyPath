@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class RuleCollectionsManagerTests: XCTestCase {
    private var preferences: IsolatedPreferenceDefaults!

    override func setUp() async throws {
        try await super.setUp()
        preferences = try IsolatedPreferenceDefaults()
    }

    override func tearDown() async throws {
        preferences = nil
        try await super.tearDown()
    }

    // MARK: - Helper Methods

    @MainActor
    private func createTestManager() async throws -> (RuleCollectionsManager, URL) {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rule-manager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let collectionStore = RuleCollectionStore(
            fileURL: tempDir.appendingPathComponent("RuleCollections.json")
        )
        let customStore = CustomRulesStore(
            fileURL: tempDir.appendingPathComponent("CustomRules.json")
        )
        let configService = ConfigurationService(configDirectory: tempDir.path)
        let manager = RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customStore,
            configurationService: configService,
            eventListener: KanataEventListener(),
            keymapPreferences: preferences.defaults,
            preferencesService: PreferencesService(leaderDefaults: preferences.defaults, defaults: preferences.defaults),
            installedPackTracker: InstalledPackTracker(fileURL: tempDir.appendingPathComponent("installed-packs.json"))
        )

        return (manager, tempDir)
    }

    // MARK: - Existing Tests

    @MainActor
    func testCatalogUpdatePreviewDefaultsToLocalRuleAndShowsAffectedKeys() async throws {
        let (manager, _) = try await createTestManager()

        var local = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation }
        )
        local.summary = "My local navigation"
        local.mappings = [KeyMapping(input: "q", action: .keystroke(key: "left"))]
        manager.ruleCollections = [local]

        let preview = try XCTUnwrap(manager.catalogUpdatePreviews().first { $0.id == local.id })

        XCTAssertEqual(preview.existing.summary, "My local navigation")
        XCTAssertTrue(preview.changes.contains {
            $0.title == "Q" && $0.current.contains("←") && $0.proposed.isEmpty
        })
        XCTAssertFalse(preview.isPackManaged)
        XCTAssertTrue(preview.canApply)
    }

    @MainActor
    func testCatalogUpdatePreviewDoesNotOfferPackManagedRule() async throws {
        let (manager, _) = try await createTestManager()

        var local = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation }
        )
        local.mappings = [KeyMapping(input: "q", action: .keystroke(key: "left"))]
        local.owningPackID = "example-pack"
        manager.ruleCollections = [local]

        let preview = try XCTUnwrap(manager.catalogUpdatePreviews().first { $0.id == local.id })

        XCTAssertTrue(preview.isPackManaged)
        XCTAssertFalse(preview.canApply)
    }

    @MainActor
    func testApplyCatalogUpdateBacksUpLocalRuleAndReportsApplied() async throws {
        let (manager, tempDir) = try await createTestManager()

        var collections = RuleCollectionCatalog().defaultCollections()
        let index = try XCTUnwrap(collections.firstIndex { $0.id == RuleCollectionIdentifier.vimNavigation })
        collections[index].mappings = [KeyMapping(input: "q", action: .keystroke(key: "left"))]
        try await manager.ruleCollectionStore.saveCollections(collections)
        manager.ruleCollections = collections
        manager.onRulesChanged = {
            ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied)
        }

        let preview = try XCTUnwrap(manager.catalogUpdatePreviews().first { $0.id == collections[index].id })
        let result = await manager.applyCatalogUpdates(ids: [preview.id], reviewed: preview)

        XCTAssertTrue(result.saveResult.success)
        XCTAssertEqual(result.appliedCollectionIDs, [RuleCollectionIdentifier.vimNavigation])
        XCTAssertTrue(try FileManager.default.fileExists(atPath: XCTUnwrap(result.backupPath)))
        XCTAssertNotEqual(
            manager.ruleCollections.first { $0.id == preview.id }?.mappings,
            collections[index].mappings
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("RuleCollections.json").path))
    }

    @MainActor
    func testCatalogReviewComparesActionsOnTheSameKeyAndIgnoresMetadata() async throws {
        let (manager, _) = try await createTestManager()
        var local = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation }
        )
        local.summary = "My local navigation"
        manager.ruleCollections = [local]
        XCTAssertTrue(manager.catalogUpdatePreviews().isEmpty)

        let index = try XCTUnwrap(local.mappings.firstIndex { $0.input == "h" })
        local.mappings[index] = KeyMapping(input: "h", action: .keystroke(key: "right"))
        manager.ruleCollections = [local]

        let preview = try XCTUnwrap(manager.catalogUpdatePreviews().first)
        let change = try XCTUnwrap(preview.changes.first { $0.title == "H" })
        XCTAssertEqual(change.current, "→")
        XCTAssertEqual(change.proposed, "←")
    }

    @MainActor
    func testCatalogReviewRejectsAShortcutEditedAfterOpeningTheReview() async throws {
        let (manager, _) = try await createTestManager()
        var collections = RuleCollectionCatalog().defaultCollections()
        let index = try XCTUnwrap(collections.firstIndex { $0.id == RuleCollectionIdentifier.vimNavigation })
        collections[index].mappings = [KeyMapping(input: "q", action: .keystroke(key: "left"))]
        try await manager.ruleCollectionStore.saveCollections(collections)
        manager.ruleCollections = collections
        let preview = try XCTUnwrap(manager.catalogUpdatePreviews().first { $0.id == collections[index].id })

        collections[index].mappings = [KeyMapping(input: "q", action: .keystroke(key: "right"))]
        try await manager.ruleCollectionStore.saveCollections(collections)
        let result = await manager.applyCatalogUpdates(ids: [preview.id], reviewed: preview)

        XCTAssertFalse(result.saveResult.success)
        XCTAssertNil(result.backupPath)
        let persisted = try await manager.ruleCollectionStore.loadForMutation()
        XCTAssertEqual(persisted, collections)
    }

    @MainActor
    func testCombinedCatalogUpdateConflictRejectsBatchBeforeBackup() async throws {
        let (manager, tempDir) = try await createTestManager()

        let firstID = UUID()
        let secondID = UUID()
        let first = RuleCollection(name: "First", summary: "Local", category: .custom, mappings: [
            KeyMapping(input: "a", action: .keystroke(key: "left"))
        ], isEnabled: true, icon: "1.circle")
        let second = RuleCollection(name: "Second", summary: "Local", category: .custom, mappings: [
            KeyMapping(input: "b", action: .keystroke(key: "right"))
        ], isEnabled: true, icon: "2.circle")
        let localFirst = RuleCollection(id: firstID, name: first.name, summary: first.summary, category: first.category, mappings: first.mappings, isEnabled: true, icon: first.icon)
        let localSecond = RuleCollection(id: secondID, name: second.name, summary: second.summary, category: second.category, mappings: second.mappings, isEnabled: true, icon: second.icon)
        var proposedFirst = localFirst
        proposedFirst.mappings = [KeyMapping(input: "x", action: .keystroke(key: "left"))]
        var proposedSecond = localSecond
        proposedSecond.mappings = [KeyMapping(input: "x", action: .keystroke(key: "right"))]
        manager.ruleCollections = [localFirst, localSecond]

        let previews = [
            CatalogUpdatePreview(existing: localFirst, proposed: proposedFirst, changes: [], conflictDescription: nil, isPackManaged: false),
            CatalogUpdatePreview(existing: localSecond, proposed: proposedSecond, changes: [], conflictDescription: nil, isPackManaged: false)
        ]

        XCTAssertNotNil(manager.combinedCatalogUpdateConflict(in: previews))
        XCTAssertEqual(manager.ruleCollections, [localFirst, localSecond])
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent(".backups").path))
    }

    @MainActor
    func testToggleRehydratesMissingCatalogCollection() async throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rule-manager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let collectionStore = RuleCollectionStore(
            fileURL: tempDir.appendingPathComponent("RuleCollections.json")
        )
        let customStore = CustomRulesStore(
            fileURL: tempDir.appendingPathComponent("CustomRules.json")
        )
        let configService = ConfigurationService(configDirectory: tempDir.path)
        let manager = RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customStore,
            configurationService: configService,
            eventListener: KanataEventListener()
        )

        // Start with only macOS Function Keys (simulate post-reset subset)
        let catalog = RuleCollectionCatalog()
        let macOnly = try XCTUnwrap(catalog.defaultCollections().first {
            $0.id == RuleCollectionIdentifier.macFunctionKeys
        })
        await manager.replaceCollections([macOnly])
        XCTAssertFalse(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.vimNavigation })

        // Toggling Vim when missing should rehydrate from catalog and enable it
        await manager.toggleCollection(id: RuleCollectionIdentifier.vimNavigation, isEnabled: true)

        XCTAssertTrue(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.vimNavigation && $0.isEnabled })

        // Persisted store should also include the rehydrated collection
        let persisted = await collectionStore.loadCollections()
        XCTAssertTrue(persisted.contains { $0.id == RuleCollectionIdentifier.vimNavigation && $0.isEnabled })
    }

    func testGenerateConfigIncludesMomentaryActivatorAlias() throws {
        let catalog = RuleCollectionCatalog()
        var vim = try XCTUnwrap(catalog.defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation })

        vim.isEnabled = true // Explicit supported profile, independent of fresh defaults.
        let config = KanataConfiguration.generateFromCollections([vim])

        // Momentary activator exposes layer-while-held navigation
        XCTAssertTrue(
            config.contains("(layer-while-held nav)"),
            "Momentary activator should activate the nav layer via layer-while-held"
        )
        XCTAssertTrue(config.contains("(deflayer nav"), "Navigation layer block should be emitted")
    }

    @MainActor
    func testMakeCustomRulePreservesExistingShiftedOutputForSameInput() async throws {
        let (manager, _) = try await createTestManager()

        let original = CustomRule(input: "g", action: .keystroke(key: "M-up"), shiftedOutput: "M-down", isEnabled: true)
        let saved = await manager.saveCustomRule(original)
        XCTAssertTrue(saved)

        let updated = manager.makeCustomRule(input: "g", output: "home")

        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.input, "g")
        XCTAssertEqual(updated.action.outputString, "home")
        XCTAssertEqual(updated.shiftedOutput, "M-down")
    }

    @MainActor
    func testShiftedOutputCustomRulePersistsAndRendersForkAliasAfterBootstrap() async throws {
        let (manager, tempDir) = try await createTestManager()

        let shiftedRule = CustomRule(
            title: "Shift-aware nav",
            input: "g",
            action: .keystroke(key: "M-up"),
            shiftedOutput: "M-down",
            isEnabled: true
        )

        let saved = await manager.saveCustomRule(shiftedRule)
        XCTAssertTrue(saved, "Shifted-output custom rule should save successfully")

        let collectionStore = RuleCollectionStore(
            fileURL: tempDir.appendingPathComponent("RuleCollections.json")
        )
        let customStore = CustomRulesStore(
            fileURL: tempDir.appendingPathComponent("CustomRules.json")
        )
        let configService = ConfigurationService(configDirectory: tempDir.path)
        let reloadedManager = RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customStore,
            configurationService: configService,
            eventListener: KanataEventListener()
        )

        await reloadedManager.bootstrap()

        let reloadedRule = try XCTUnwrap(reloadedManager.customRules.first { $0.input == "g" })
        XCTAssertEqual(reloadedRule.action.outputString, "M-up")
        XCTAssertEqual(reloadedRule.shiftedOutput, "M-down")

        let configPath = tempDir.appendingPathComponent("keypath.kbd")
        let config = try String(contentsOf: configPath, encoding: .utf8)

        XCTAssertTrue(config.contains("fork_base_g"), "Shifted output should render a fork alias for g on base layer")
        XCTAssertTrue(config.contains("(fork"), "Config should include a fork action for shifted output")
        XCTAssertTrue(config.contains("(lsft rsft)"), "Shifted branch should be bound to Shift keys")
        XCTAssertTrue(
            config.contains("(multi lmet up)") || config.contains("M-up"),
            "Default branch should include the non-shift output"
        )
        XCTAssertTrue(
            config.contains("(multi lmet down)") || config.contains("M-down"),
            "Shift branch should include the shifted output"
        )
    }

    // MARK: - Function Key Mode Tests

    func testFunctionKeyMappingsMediaMode() {
        let mappings = RuleCollectionCatalog.functionKeyMappings(for: .media)

        XCTAssertEqual(mappings.count, 12, "Should have 12 function key mappings")

        // Verify media key outputs
        XCTAssertTrue(mappings.contains { $0.input == "f1" && $0.action.outputString == "brdn" }, "F1 should map to brightness down")
        XCTAssertTrue(mappings.contains { $0.input == "f2" && $0.action.outputString == "brup" }, "F2 should map to brightness up")
        XCTAssertTrue(mappings.contains { $0.input == "f7" && $0.action.outputString == "prev" }, "F7 should map to previous track")
        XCTAssertTrue(mappings.contains { $0.input == "f8" && $0.action.outputString == "pp" }, "F8 should map to play/pause")
        XCTAssertTrue(mappings.contains { $0.input == "f10" && $0.action.outputString == "mute" }, "F10 should map to mute")
        XCTAssertTrue(mappings.contains { $0.input == "f12" && $0.action.outputString == "volu" }, "F12 should map to volume up")
    }

    func testFunctionKeyMappingsFunctionMode() {
        let mappings = RuleCollectionCatalog.functionKeyMappings(for: .function)

        XCTAssertEqual(mappings.count, 12, "Should have 12 function key mappings")

        // Verify passthrough outputs (each F-key maps to itself)
        for i in 1 ... 12 {
            let key = "f\(i)"
            XCTAssertTrue(
                mappings.contains { $0.input == key && $0.action.outputString == key },
                "\(key.uppercased()) should pass through as \(key)"
            )
        }
    }

    func testFunctionKeyModeConversion() {
        // Test Bool -> FunctionKeyMode conversion
        XCTAssertEqual(FunctionKeyMode(preferMediaKeys: true), .media)
        XCTAssertEqual(FunctionKeyMode(preferMediaKeys: false), .function)

        // Test FunctionKeyMode -> Bool conversion
        XCTAssertTrue(FunctionKeyMode.media.preferMediaKeys)
        XCTAssertFalse(FunctionKeyMode.function.preferMediaKeys)
    }

    func testCatalogExposesHomeRowModsAndLayerToggles() {
        let ids = Set(RuleCollectionCatalog().defaultCollections().map(\.id))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.homeRowMods))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.homeRowLayerToggles))
    }

    @MainActor
    func testUnsupportedMediaRulesRefuseWithoutChangingSavedState() async throws {
        let (manager, tempDir) = try await createTestManager()
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        let baseline = CustomRule(input: "q", action: .keystroke(key: "a"), isEnabled: true, createdAt: Date(timeIntervalSince1970: 42))
        let saved = await manager.saveCustomRule(baseline)
        XCTAssertTrue(saved)
        let configURL = tempDir.appendingPathComponent("keypath.kbd")
        let rulesURL = tempDir.appendingPathComponent("CustomRules.json")
        let originalConfig = try Data(contentsOf: configURL)
        let originalRulesFile = try Data(contentsOf: rulesURL)
        let originalCollections = manager.ruleCollections
        let originalRules = manager.customRules
        var refusalMessages: [String] = []
        manager.onError = { refusalMessages.append($0) }

        for unsupported in [
            // Caps to F18 is no longer refused: the reserved key moves instead, and
            // media keys are posted (phase 6); Fn is a key the session cannot emit.
            CustomRule(input: "caps", action: .keystroke(key: "fn"), isEnabled: true),
            CustomRule(input: "f8", action: .keystroke(key: "fn"), isEnabled: true),
        ] {
            let accepted = await manager.saveCustomRule(unsupported)
            XCTAssertFalse(accepted, "Unsupported session behavior must be refused")
            XCTAssertEqual(manager.ruleCollections, originalCollections)
            XCTAssertEqual(manager.customRules, originalRules)
            XCTAssertEqual(try Data(contentsOf: configURL), originalConfig)
            XCTAssertEqual(try Data(contentsOf: rulesURL), originalRulesFile)
        }
        XCTAssertEqual(refusalMessages.count, 2, "Each unsupported save should report its refusal")
    }

    // MARK: - Conflict Detection Tests

    @MainActor
    func testCustomRuleConflictWithCustomRule_WarnsButAllows() async throws {
        let (manager, _) = try await createTestManager()

        var conflictContext: RuleConflictContext?
        manager.onConflictResolution = { context in
            conflictContext = context
            return .keepNew
        }

        // Create first custom rule mapping q -> esc
        let rule1 = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: true)
        let saved1 = await manager.saveCustomRule(rule1)
        XCTAssertTrue(saved1, "First rule should save successfully")

        // Create second custom rule with same input (conflict!)
        let rule2 = CustomRule(input: "q", action: .keystroke(key: "tab"), isEnabled: true)
        let saved2 = await manager.saveCustomRule(rule2)

        // Should resolve via conflict handler and still save
        XCTAssertTrue(saved2, "Second rule should save after conflict resolution")
        XCTAssertNotNil(conflictContext, "Conflict resolution should be requested")
        XCTAssertTrue(
            conflictContext?.conflictingKeys.contains("q") ?? false,
            "Conflict should include the conflicting key"
        )

        // Both rules should exist, but the original should be disabled
        XCTAssertEqual(manager.customRules.count, 2, "Both rules should be saved")
        XCTAssertFalse(
            manager.customRules.contains { $0.input == "q" && $0.action.outputString == "esc" && $0.isEnabled },
            "Original conflicting rule should be disabled"
        )
    }

    /// A pack can collide with more than one rule. Each is asked about, and a no to any
    /// of them leaves them all as they were.
    @MainActor
    func testEveryConflictIsSettledBeforeAPackIsTurnedOn() async throws {
        for keepsLast in [false, true] {
            let (manager, _) = try await createTestManager()
            var saveDialogs = 0
            manager.onMappingConflictResolution = { _ in saveDialogs += 1; return nil }
            let pack = RuleCollection(
                name: "Two keys", summary: "", category: .custom,
                mappings: [KeyMapping(input: "q", action: .keystroke(key: "right")), KeyMapping(input: "w", action: .keystroke(key: "left"))],
                isEnabled: false
            )
            await manager.addCollection(pack)
            for key in ["q", "w"] {
                let saved = await manager.saveCustomRule(CustomRule(input: key, action: .keystroke(key: "esc")))
                XCTAssertTrue(saved)
            }
            let before = manager.customRules
            var asked: [String] = []
            manager.onConflictResolution = { context in
                asked += context.conflictingKeys
                return keepsLast && asked.count == 2 ? .keepExisting : .keepNew
            }

            await manager.toggleCollection(id: pack.id, isEnabled: true, bypassOwnershipCheck: true)

            XCTAssertEqual(asked.sorted(), ["q", "w"])
            XCTAssertEqual(saveDialogs, 0, "nothing is left for the save to refuse")
            XCTAssertEqual(manager.ruleCollections.first { $0.id == pack.id }?.isEnabled, !keepsLast)
            if keepsLast {
                XCTAssertEqual(manager.customRules.map(\.id), before.map(\.id))
                XCTAssertTrue(manager.customRules.allSatisfy(\.isEnabled))
            } else {
                XCTAssertTrue(manager.customRules.allSatisfy { !$0.isEnabled })
            }
        }
    }

    /// Nothing else is turned off for a rule that the Leader key blocks anyway.
    @MainActor
    func testAClashWithTheLeaderKeyTurnsNothingOff() async throws {
        let (manager, _) = try await createTestManager()
        manager.preferencesService.leaderKeyPreference = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        let saved = await manager.saveCustomRule(CustomRule(input: "q", action: .keystroke(key: "esc")))
        XCTAssertTrue(saved)
        let before = manager.snapshotRuleState()
        let pack = RuleCollection(
            name: "Leader and Q", summary: "", category: .custom,
            mappings: [KeyMapping(input: "q", action: .keystroke(key: "right"))],
            momentaryActivator: MomentaryActivator(input: "space", targetLayer: .custom("sym"))
        )
        for newWins in [true, false] {
            var asked = 0
            manager.onConflictResolution = { _ in asked += 1; return .keepNew }
            _ = await manager.settleConflicts(of: .collection(pack), newWins: newWins)
            XCTAssertEqual(manager.snapshotRuleState(), before)
            XCTAssertEqual(asked > 0, !newWins)
        }
    }

    /// Saving and turning on a rule settle every conflict too.
    @MainActor
    func testARuleThatWinsTurnsOffEveryOther() async throws {
        let (manager, _) = try await createTestManager()
        let rules = ["esc", "tab"].map { CustomRule(input: "q", action: .keystroke(key: $0)) }
        manager.customRules = rules
        let new = CustomRule(input: "q", action: .keystroke(key: "ret"))
        let outcome = await manager.settleConflicts(of: .customRule(new), newWins: true)
        XCTAssertEqual(outcome, .settled)
        XCTAssertTrue(manager.customRules.allSatisfy { !$0.isEnabled })
    }

    @MainActor
    func testCustomRuleConflictWithCollection_WarnsButAllows() async throws {
        let (manager, _) = try await createTestManager()

        var conflictContext: RuleConflictContext?
        let collection = RuleCollection(
            name: "Supported base conflict", summary: "q to right", category: .custom,
            mappings: [KeyMapping(input: "q", action: .keystroke(key: "right"))],
            isEnabled: false
        )
        await manager.addCollection(collection)

        manager.onConflictResolution = { context in
            conflictContext = context
            return .keepNew
        }

        // Enable supported base collection (maps q -> right)
        await manager.toggleCollection(
            id: collection.id,
            isEnabled: true,
            bypassOwnershipCheck: true
        )
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == collection.id && $0.isEnabled })

        // Create custom rule with same input (q)
        let rule = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: true)
        let saved = await manager.saveCustomRule(rule)

        // Should resolve via conflict handler and still save
        XCTAssertTrue(saved, "Rule should save after conflict resolution")
        XCTAssertNotNil(conflictContext, "Conflict resolution should be requested")
        XCTAssertTrue(
            conflictContext?.conflictingKeys.contains("q") ?? false,
            "Conflict should include the conflicting key"
        )
        XCTAssertFalse(
            manager.ruleCollections.contains { $0.id == collection.id && $0.isEnabled },
            "Conflicting collection should be disabled"
        )
    }

    @MainActor
    func testCustomRuleConflictWithCollectionOnCustomLayer_WarnsButAllows() async throws {
        let (manager, _) = try await createTestManager()

        var conflictContext: RuleConflictContext?
        manager.onConflictResolution = { context in
            conflictContext = context
            return .keepNew
        }

        let launcherCollection = RuleCollection(
            id: UUID(),
            name: "Quick Launcher",
            summary: "Launcher layer mappings",
            category: .productivity,
            mappings: [KeyMapping(input: "a", action: .keystroke(key: "b"))],
            isEnabled: true,
            targetLayer: .custom("launcher")
        )

        await manager.replaceCollections([launcherCollection])

        let systemActionRule = CustomRule(
            input: "a",
            action: .systemAction(id: "spotlight"),
            isEnabled: true,
            targetLayer: .custom("launcher")
        )
        let saved = await manager.saveCustomRule(systemActionRule)

        XCTAssertTrue(saved, "Rule should save after conflict resolution on custom layer")
        XCTAssertNotNil(conflictContext, "Conflict resolution should be requested")
        XCTAssertTrue(
            conflictContext?.conflictingKeys.contains("a") ?? false,
            "Conflict should include the conflicting key"
        )
        XCTAssertFalse(
            manager.ruleCollections.contains { $0.id == launcherCollection.id && $0.isEnabled },
            "Conflicting collection should be disabled"
        )
    }

    @MainActor
    func testToggleCustomRule_ConflictWarnsButEnables() async throws {
        let (manager, _) = try await createTestManager()

        var conflictContext: RuleConflictContext?
        manager.onConflictResolution = { context in
            conflictContext = context
            return .keepNew
        }

        // Create two rules with same input, both initially disabled
        var rule1 = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: false)
        var rule2 = CustomRule(input: "q", action: .keystroke(key: "tab"), isEnabled: false)

        // Save both (no conflict since both disabled)
        await manager.saveCustomRule(rule1)
        await manager.saveCustomRule(rule2)
        rule1 = try XCTUnwrap(manager.customRules.first { $0.action.outputString == "esc" })
        rule2 = try XCTUnwrap(manager.customRules.first { $0.action.outputString == "tab" })

        // Enable first - no warning
        await manager.toggleCustomRule(id: rule1.id, isEnabled: true)
        XCTAssertNil(conflictContext, "No conflict for first enable")

        // Enable second - should warn
        await manager.toggleCustomRule(id: rule2.id, isEnabled: true)
        XCTAssertNotNil(conflictContext, "Conflict resolution should be requested")

        // Only the new rule should be enabled
        let enabledRules = manager.customRules.filter(\.isEnabled)
        XCTAssertEqual(enabledRules.count, 1, "Only one rule should remain enabled")
        XCTAssertTrue(enabledRules.contains { $0.id == rule2.id }, "New rule should be enabled")
    }

    @MainActor
    func testNoConflictWarning_WhenNoOverlap() async throws {
        let (manager, _) = try await createTestManager()

        var warningReceived: String?
        manager.onWarning = { warningReceived = $0 }

        // Create two rules with different inputs
        let rule1 = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: true)
        let rule2 = CustomRule(input: "tab", action: .keystroke(key: "ret"), isEnabled: true)

        await manager.saveCustomRule(rule1)
        await manager.saveCustomRule(rule2)

        // No warnings should occur
        XCTAssertNil(warningReceived, "No warning should occur when rules don't conflict")
        XCTAssertEqual(manager.customRules.count, 2)
    }

    @MainActor
    func testDisabledRuleDoesNotConflict() async throws {
        let (manager, _) = try await createTestManager()

        var warningReceived: String?
        manager.onWarning = { warningReceived = $0 }

        // Create disabled rule
        let rule1 = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: false)
        await manager.saveCustomRule(rule1)

        // Create enabled rule with same input - should NOT conflict (first is disabled)
        let rule2 = CustomRule(input: "q", action: .keystroke(key: "tab"), isEnabled: true)
        await manager.saveCustomRule(rule2)

        XCTAssertNil(warningReceived, "Disabled rules should not trigger conflict warnings")
    }

    @MainActor
    func testConflictInfo_ContainsCorrectKeys() async throws {
        let (manager, _) = try await createTestManager()

        var conflictContext: RuleConflictContext?
        manager.onConflictResolution = { context in
            conflictContext = context
            return .keepNew
        }

        // Create conflicting rules
        let rule1 = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: true)
        await manager.saveCustomRule(rule1)

        let rule2 = CustomRule(input: "q", action: .keystroke(key: "tab"), isEnabled: true)
        await manager.saveCustomRule(rule2)

        // Conflict context should contain the key name
        XCTAssertNotNil(conflictContext)
        XCTAssertTrue(conflictContext?.conflictingKeys.contains("q") ?? false, "Conflict should mention the key")
    }

    @MainActor
    func testIdenticalMomentaryActivatorsDoNotWarn() async throws {
        let (manager, _) = try await createTestManager()

        var warningReceived: String?
        manager.onWarning = { warningReceived = $0 }

        let first = RuleCollection(
            name: "Nav",
            summary: "Navigation layer",
            category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true,
            targetLayer: .navigation,
            momentaryActivator: MomentaryActivator(input: "space", targetLayer: .navigation)
        )

        let second = RuleCollection(
            name: "Delete Enh",
            summary: "Delete tweaks",
            category: .navigation,
            mappings: [KeyMapping(input: "d", action: .keystroke(key: "del"))],
            isEnabled: false,
            targetLayer: .navigation,
            momentaryActivator: MomentaryActivator(input: "space", targetLayer: .navigation)
        )

        await manager.replaceCollections([first, second])
        await manager.toggleCollection(id: second.id, isEnabled: true)

        XCTAssertNil(warningReceived, "Identical activators should not trigger a conflict warning")
        let updated = manager.ruleCollections
        for collection in [first, second] {
            XCTAssertEqual(updated.first { $0.id == collection.id }?.momentaryActivator, collection.momentaryActivator, collection.name)
        }
    }

    // KindaVim ⇄ Vim Navigation conflict-resolution tests were removed when
    // the KindaVim rule collection was retired from the catalog; KindaVim now
    // ships as a visual-only pack and the mutex is enforced by PackInstaller.

    @MainActor
    func testNeovimReferenceCoexistsWithVimNavigationWithoutConflictDialog() async throws {
        let (manager, _) = try await createTestManager()

        var conflictDialogRequested = false
        manager.onConflictResolution = { _ in
            conflictDialogRequested = true
            return .keepNew
        }

        let catalogCollections = RuleCollectionCatalog().defaultCollections().map { collection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.vimNavigation { collection.isEnabled = true }
            return collection
        }
        await manager.replaceCollections(catalogCollections)

        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.vimNavigation && $0.isEnabled },
            "Explicit Vim profile should start enabled"
        )
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.neovimTerminal && !$0.isEnabled },
            "Neovim Terminal should start disabled from catalog defaults"
        )

        await manager.toggleCollection(id: RuleCollectionIdentifier.neovimTerminal, isEnabled: true)

        XCTAssertFalse(conflictDialogRequested, "Neovim reference should not trigger conflict dialog against Vim shortcuts")
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.neovimTerminal && $0.isEnabled },
            "Neovim Terminal should remain enabled"
        )
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.vimNavigation && $0.isEnabled },
            "Vim shortcuts should remain enabled alongside Neovim reference"
        )
    }

    @MainActor
    func testAddCollectionConflictKeepNew_DisablesExistingAndEnablesNew() async throws {
        let (manager, _) = try await createTestManager()

        manager.onConflictResolution = { _ in .keepNew }

        let existing = RuleCollection(
            id: UUID(),
            name: "Existing",
            summary: "Existing conflicting rule",
            category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true,
            targetLayer: .navigation
        )

        let replacement = RuleCollection(
            id: UUID(),
            name: "Replacement",
            summary: "Replacement conflicting rule",
            category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "right"))],
            isEnabled: true,
            targetLayer: .navigation
        )

        await manager.replaceCollections([existing])
        await manager.addCollection(replacement)

        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == replacement.id && $0.isEnabled },
            "Replacement collection should be enabled after keepNew"
        )
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == existing.id && !$0.isEnabled },
            "Existing collection should be disabled after keepNew"
        )
    }

    @MainActor
    func testToggleCollectionConflictKeepNew_DisablesConflictingCustomRule() async throws {
        let (manager, _) = try await createTestManager()

        let collection = RuleCollection(
            name: "Supported base conflict", summary: "q to right", category: .custom,
            mappings: [KeyMapping(input: "q", action: .keystroke(key: "right"))],
            isEnabled: false
        )
        await manager.addCollection(collection)

        manager.onConflictResolution = { _ in .keepNew }

        var conflictingCustomRule = CustomRule(input: "q", action: .keystroke(key: "esc"), isEnabled: true)
        let initialRuleSaved = await manager.saveCustomRule(conflictingCustomRule)
        XCTAssertTrue(initialRuleSaved)
        conflictingCustomRule = try XCTUnwrap(manager.customRules.first { $0.input == "q" && $0.action.outputString == "esc" })

        await manager.toggleCollection(
            id: collection.id,
            isEnabled: true,
            bypassOwnershipCheck: true
        )

        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == collection.id && $0.isEnabled },
            "Collection should be enabled after choosing keepNew"
        )
        XCTAssertTrue(
            manager.customRules.contains { $0.id == conflictingCustomRule.id && !$0.isEnabled },
            "Conflicting custom rule should be disabled after choosing keepNew"
        )
    }

    @MainActor
    func testChangingAndDisablingLeaderKeepsLauncherAndNestedLayerKeys() async throws {
        let (manager, _) = try await createTestManager()

        manager.preferencesService.leaderKeyPreference = .default
        defer { manager.preferencesService.leaderKeyPreference = .default }

        let collections = RuleCollectionCatalog().defaultCollections().map { collection in
            var collection = collection
            if collection.momentaryActivator != nil,
               collection.id != RuleCollectionIdentifier.vimNavigation
            {
                collection.isEnabled = false
            }
            return collection
        }
        await manager.replaceCollections(collections)
        func activators(leader: Bool) -> [UUID: String] {
            Dictionary(uniqueKeysWithValues: manager.ruleCollections.compactMap { collection in
                guard let activator = collection.momentaryActivator,
                      (activator.sourceLayer == .base && activator.targetLayer == .navigation) == leader
                else { return nil }
                return (collection.id, activator.input)
            })
        }

        let independent = activators(leader: false)
        XCTAssertFalse(independent.isEmpty)
        XCTAssertFalse(activators(leader: true).isEmpty)
        await manager.updateLeaderKey("tab")
        XCTAssertEqual(Set(activators(leader: true).values), ["tab"])
        XCTAssertEqual(activators(leader: false), independent)

        await manager.updateCollectionOutput(id: RuleCollectionIdentifier.leaderKey, output: "rctl")
        XCTAssertEqual(Set(activators(leader: true).values), ["rctl"])
        XCTAssertEqual(activators(leader: false), independent)

        await manager.toggleCollection(id: RuleCollectionIdentifier.leaderKey, isEnabled: false, bypassOwnershipCheck: true)
        XCTAssertEqual(Set(activators(leader: true).values), ["space"])
        XCTAssertEqual(activators(leader: false), independent)
    }

    func testFirstPathCanEnableItsChosenLeaderInTheSameSave() async throws {
        let (manager, directory) = try await createTestManager()
        let catalog = RuleCollectionCatalog().defaultCollections()
        var leader = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.configuration.updateSelectedOutput("rctl")
        leader.isEnabled = false
        let nav = RuleCollection(
            name: "Navigation", summary: "", category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            targetLayer: .navigation
        )
        await manager.replaceCollections([leader, nav])
        let paths = SequencesConfig(sequences: [.navigationPreset])
        manager.onPrerequisiteResolution = { context in
            XCTAssertEqual(context.recommendedProviderIDs, [RuleCollectionIdentifier.leaderKey])
            return nil
        }
        let cancelled = await manager.updateSequencesConfig(id: RuleCollectionIdentifier.sequences, config: paths)
        XCTAssertFalse(cancelled)
        XCTAssertFalse(manager.preferencesService.leaderKeyPreference.enabled)
        XCTAssertFalse(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.sequences && $0.isEnabled })

        manager.onPrerequisiteResolution = { _ in .enableRequiredProvidersAndApply }
        let saved = await manager.updateSequencesConfig(id: RuleCollectionIdentifier.sequences, config: paths)
        XCTAssertTrue(saved)
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.leaderKey && $0.isEnabled })
        XCTAssertEqual(manager.preferencesService.leaderKeyPreference, LeaderKeyPreference(key: "rctl", targetLayer: .navigation, enabled: true))
        let config = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(config.contains("layer_nav_rctl (tap-hold 0"))
        XCTAssertTrue(config.contains("(sequence 500 hidden-suppressed)"))
        XCTAssertFalse(config.contains("f17"))

        var warning: RuleDependentResolutionDialogModel?
        manager.onDependentResolution = { context in
            warning = RuleDependentResolutionDialogModel(context: context)
            return nil
        }
        let disabled = await manager.toggleCollection(id: leader.id, isEnabled: false, bypassOwnershipCheck: true)
        XCTAssertFalse(disabled)
        let sequenceRow = try XCTUnwrap(warning?.rows.first {
            $0.id.dependentID == RuleCollectionIdentifier.sequences && $0.id.capability == .keyAlias(.leader)
        })
        XCTAssertTrue(sequenceRow.usageSummary.contains(leader.name))
        XCTAssertTrue(manager.preferencesService.leaderKeyPreference.enabled)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8), config)

        let revised = SequencesConfig(sequences: [.navigationPreset], globalTimeout: 700)
        let updated = await manager.updateSequencesConfig(id: RuleCollectionIdentifier.sequences, config: revised)
        XCTAssertTrue(updated, "An edit to active paths is still a successful save")
        XCTAssertEqual(manager.ruleCollections.first { $0.id == RuleCollectionIdentifier.sequences }?.configuration.sequencesConfig, revised)
    }

    func testEnablingSavedPathsFromRulesCommitsTheSelectedLeaderOnce() async throws {
        let (manager, directory) = try await createTestManager()
        let catalog = RuleCollectionCatalog().defaultCollections()
        var leader = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.configuration.updateSelectedOutput("rctl")
        leader.isEnabled = false
        var editor = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.sequences })
        editor.configuration.updateSequencesConfig(.init(sequences: [.navigationPreset]))
        editor.isEnabled = false
        let nav = RuleCollection(
            name: "Navigation", summary: "", category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            targetLayer: .navigation
        )
        await manager.replaceCollections([leader, nav, editor])
        manager.onPrerequisiteResolution = { context in
            XCTAssertEqual(context.operation, .enable)
            XCTAssertEqual(context.recommendedProviderIDs, [RuleCollectionIdentifier.leaderKey])
            return .enableRequiredProvidersAndApply
        }
        var writes = 0
        manager.onBeforeSave = { writes += 1 }
        let applied = await manager.toggleCollection(id: editor.id, isEnabled: true, bypassOwnershipCheck: true)
        XCTAssertTrue(applied)
        XCTAssertEqual(writes, 1)
        let selected = LeaderKeyPreference(key: "rctl", targetLayer: .navigation, enabled: true)
        XCTAssertEqual(manager.preferencesService.leaderKeyPreference, selected)
        let data = preferences.defaults.data(forKey: PreferencesService.leaderKeyPreferenceKey)
        XCTAssertEqual(LeaderKeyPreference(persistedData: data), selected)
        let config = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(config.contains("layer_nav_rctl (tap-hold 0"))
        XCTAssertTrue(config.contains("(sequence 500 hidden-suppressed)"))
        XCTAssertFalse(config.contains("f17"))
    }

    func testSaveAnywayKeepsPathsWithoutArmingLeaderOrReservingAKey() async throws {
        let (manager, directory) = try await createTestManager()
        let nav = RuleCollection(
            name: "Navigation", summary: "", category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            targetLayer: .navigation
        )
        await manager.replaceCollections([nav])
        let editorID = RuleCollectionIdentifier.sequences
        let draft = SequencesConfig(sequences: [.navigationPreset])
        var asked = false
        manager.onPrerequisiteResolution = { context in
            asked = true
            XCTAssertEqual(context.recommendedProviderIDs, [RuleCollectionIdentifier.leaderKey])
            return .applyWithoutProviders
        }
        let saved = await manager.updateSequencesConfig(id: editorID, config: draft)
        XCTAssertTrue(saved)
        XCTAssertTrue(asked)
        XCTAssertFalse(manager.preferencesService.leaderKeyPreference.enabled)
        let editor = try XCTUnwrap(manager.committedRuleCollections.first { $0.id == editorID })
        XCTAssertTrue(editor.isEnabled)
        XCTAssertEqual(editor.configuration.sequencesConfig, draft)
        let config = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertFalse(config.contains("(sequence "))
        XCTAssertFalse(config.contains("(defseq"))
        XCTAssertFalse(config.contains("f17"))
    }

    func testFirstPathInEnabledEditorOffersAbsentLeaderAndWaitsForConfirmation() async throws {
        let (manager, _) = try await createTestManager()
        let catalog = RuleCollectionCatalog().defaultCollections()
        var editor = try XCTUnwrap(catalog.first { $0.id == RuleCollectionIdentifier.sequences })
        let saved = SequencesConfig(globalTimeout: 700)
        editor.isEnabled = true
        editor.configuration.updateSequencesConfig(saved)
        let nav = RuleCollection(
            name: "Navigation", summary: "", category: .navigation,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            targetLayer: .navigation
        )
        await manager.replaceCollections([nav, editor])
        var asked = false
        manager.onPrerequisiteResolution = { context in
            asked = true
            XCTAssertEqual(context.recommendedProviderIDs, [RuleCollectionIdentifier.leaderKey])
            return nil
        }
        let draft = SequencesConfig(sequences: [.navigationPreset])
        let applied = await manager.updateSequencesConfig(id: editor.id, config: draft)
        XCTAssertTrue(asked)
        XCTAssertFalse(applied)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == editor.id }?.configuration.sequencesConfig, saved)
        XCTAssertFalse(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.leaderKey })

        manager.onPrerequisiteResolution = { _ in .enableRequiredProvidersAndApply }
        let accepted = await manager.updateSequencesConfig(id: editor.id, config: draft)
        XCTAssertTrue(accepted)
        XCTAssertTrue(manager.ruleCollections.contains { $0.id == RuleCollectionIdentifier.leaderKey && $0.isEnabled })
        XCTAssertTrue(manager.preferencesService.leaderKeyPreference.enabled)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == editor.id }?.configuration.sequencesConfig, draft)
    }

    /// Issue #889: a headless mutation of the Leader Key collection's
    /// `selectedOutput` (direct JSON edit / CLI / import) does not route through
    /// `updateLeaderKey`, so loading it must reconcile the system
    /// `leaderKeyPreference` and momentary activators — otherwise config
    /// generation silently keeps the old leader key.
    @MainActor
    func testReplaceCollectionsReconcilesLeaderKeyFromSelectedOutput() async throws {
        let (manager, _) = try await createTestManager()

        // Preference starts at the default ("space"); the loaded collection asks for "tab".
        manager.preferencesService.leaderKeyPreference = .default
        defer { manager.preferencesService.leaderKeyPreference = .default }

        let collections = RuleCollectionCatalog().defaultCollections().map { collection -> RuleCollection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.leaderKey {
                collection.isEnabled = true
                collection.configuration.updateSelectedOutput("tab")
            }
            return collection
        }

        // Simulates the headless load/import path (bootstrap uses the same reconcile).
        await manager.replaceCollections(collections)

        XCTAssertEqual(
            manager.preferencesService.leaderKeyPreference.key, "tab",
            "leaderKeyPreference should be reconciled from the collection's selectedOutput"
        )
        XCTAssertTrue(
            manager.preferencesService.leaderKeyPreference.enabled,
            "enabled leader collection should mark the preference enabled"
        )
        // The leader activator (base -> nav) adopts the reconciled key...
        let navInputs = manager.ruleCollections
            .compactMap(\.momentaryActivator)
            .filter { $0.sourceLayer == .base && $0.targetLayer == .navigation }
            .map(\.input)
        XCTAssertFalse(navInputs.isEmpty)
        XCTAssertTrue(
            navInputs.allSatisfy { $0 == "tab" },
            "the leader (base -> nav) activator should adopt the reconciled leader key"
        )

        // ...but unrelated base-layer activators (Home Row Arrows "f", Quick Launcher
        // "hyper") must NOT be stomped to the leader key (issue #889 regression guard).
        let otherInputs = manager.ruleCollections
            .compactMap(\.momentaryActivator)
            .filter { !($0.sourceLayer == .base && $0.targetLayer == .navigation) }
            .map(\.input)
        XCTAssertFalse(
            otherInputs.contains("tab"),
            "non-leader momentary activators must not be rewritten to the leader key"
        )
    }

    /// Issue #889: a nil `selectedOutput` means the collection expresses no opinion, so
    /// reconciliation must leave a leader key configured via the system-preference path
    /// untouched (no fallback to the first preset). This is the regression a pre-commit
    /// review caught; lock it in.
    @MainActor
    func testReconcileLeavesPreferenceUntouchedWhenSelectedOutputNil() async throws {
        let (manager, _) = try await createTestManager()

        // Leader key deliberately configured via the system-preference path.
        manager.preferencesService.leaderKeyPreference = LeaderKeyPreference(
            key: "caps", targetLayer: .navigation, enabled: true
        )
        defer { manager.preferencesService.leaderKeyPreference = .default }

        let collections = RuleCollectionCatalog().defaultCollections().map { collection -> RuleCollection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.leaderKey {
                collection.isEnabled = true
                if var config = collection.configuration.singleKeyPickerConfig {
                    config.selectedOutput = nil
                    collection.configuration = .singleKeyPicker(config)
                }
            }
            return collection
        }

        await manager.replaceCollections(collections)

        XCTAssertEqual(
            manager.preferencesService.leaderKeyPreference.key, "caps",
            "nil selectedOutput must not clobber a system-preference leader key"
        )
        XCTAssertTrue(manager.preferencesService.leaderKeyPreference.enabled)
    }

    /// Issue #889: reconciliation only fires for an *enabled* Leader Key collection. A
    /// disabled collection — even one carrying an explicit selectedOutput — must not
    /// touch the preference.
    @MainActor
    func testReconcileSkipsWhenLeaderCollectionDisabled() async throws {
        let (manager, _) = try await createTestManager()

        manager.preferencesService.leaderKeyPreference = LeaderKeyPreference(
            key: "caps", targetLayer: .navigation, enabled: true
        )
        defer { manager.preferencesService.leaderKeyPreference = .default }

        let collections = RuleCollectionCatalog().defaultCollections().map { collection -> RuleCollection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.leaderKey {
                collection.isEnabled = false
                collection.configuration.updateSelectedOutput("tab")
            }
            return collection
        }

        await manager.replaceCollections(collections)

        XCTAssertEqual(
            manager.preferencesService.leaderKeyPreference.key, "caps",
            "a disabled Leader Key collection must not reconcile the preference"
        )
    }

    /// Issue #889: when a reconciled leader key collides with another enabled base-layer
    /// binding and no `onMappingConflictResolution` handler is registered,
    /// `regenerateConfigFromCollections` fails. The reconcile must then be rolled back
    /// atomically — both the UserDefaults-persisted `leaderKeyPreference` and the
    /// in-memory collections revert to their pre-reconcile snapshot — so the next load
    /// retries the drift cleanly instead of the idempotency guard permanently masking it.
    /// Reviewers flagged this path but couldn't exercise it blind: regen only fails on a
    /// genuine collision, which needs a real toolchain.
    @MainActor
    func testReconcileRollsBackWhenConfigRegenFails() async throws {
        let (manager, _) = try await createTestManager()

        // Baseline leader = default ("space"). The Leader Key collection asks to reconcile
        // to "f" — but explicitly enabled Home Row Arrows already owns the base-layer "f"
        // activator (base → home-arrows). With no conflict-resolution handler registered,
        // generateConfiguration throws .mappingConflicts (#463 leader-vs-activator) and
        // regen returns false.
        manager.preferencesService.leaderKeyPreference = .default
        defer { manager.preferencesService.leaderKeyPreference = .default }

        var regenFailed = false
        manager.onError = { _ in regenFailed = true }

        let collections = RuleCollectionCatalog().defaultCollections().map { collection -> RuleCollection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.homeRowArrows { collection.isEnabled = true }
            if collection.id == RuleCollectionIdentifier.leaderKey {
                collection.isEnabled = true
                collection.configuration.updateSelectedOutput("f")
            }
            return collection
        }

        // Test premise: an enabled base-layer "f" activator must exist to collide with.
        XCTAssertTrue(
            collections.contains {
                $0.id == RuleCollectionIdentifier.homeRowArrows
                    && $0.isEnabled
                    && $0.momentaryActivator?.input == "f"
                    && $0.momentaryActivator?.sourceLayer == .base
            },
            "test premise: an enabled base-layer 'f' activator must exist to collide with"
        )

        let originalCollections = manager.ruleCollections
        let originalRules = manager.customRules
        await manager.replaceCollections(collections)

        // Regen must have failed — this proves the reconcile+collision path executed
        // (a no-op reconcile would have left preference at "space" with no error).
        XCTAssertTrue(regenFailed, "a colliding reconcile should make config regen fail")

        // The preference reverts to the pre-reconcile snapshot (reconcile had mutated it
        // to "f"; the failed regen rolls it back).
        XCTAssertEqual(
            manager.preferencesService.leaderKeyPreference, .default,
            "leaderKeyPreference must revert to its pre-reconcile value after a failed regen"
        )

        // A failed replacement restores the pre-operation arrays, not the proposed
        // catalog with only its reconciled activator reverted.
        XCTAssertEqual(manager.ruleCollections, originalCollections)
        XCTAssertEqual(manager.customRules, originalRules)
    }

    @MainActor
    func testToggleCustomRuleConflictKeepNew_DisablesConflictingCollection() async throws {
        let (manager, _) = try await createTestManager()

        let collection = RuleCollection(
            name: "Supported base conflict", summary: "q to right", category: .custom,
            mappings: [KeyMapping(input: "q", action: .keystroke(key: "right"))],
            isEnabled: false
        )
        await manager.addCollection(collection)

        manager.onConflictResolution = { _ in .keepNew }

        await manager.toggleCollection(
            id: collection.id,
            isEnabled: true,
            bypassOwnershipCheck: true
        )
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == collection.id && $0.isEnabled },
            "Collection should start enabled"
        )

        var replacementRule = CustomRule(input: "q", action: .keystroke(key: "tab"), isEnabled: false)
        let replacementRuleSaved = await manager.saveCustomRule(replacementRule)
        XCTAssertTrue(replacementRuleSaved)
        replacementRule = try XCTUnwrap(manager.customRules.first { $0.input == "q" && $0.action.outputString == "tab" })

        await manager.toggleCustomRule(id: replacementRule.id, isEnabled: true)

        XCTAssertTrue(
            manager.customRules.contains { $0.id == replacementRule.id && $0.isEnabled },
            "Custom rule should be enabled after choosing keepNew"
        )
        XCTAssertTrue(
            manager.ruleCollections.contains { $0.id == collection.id && !$0.isEnabled },
            "Conflicting collection should be disabled after choosing keepNew"
        )
    }

    // MARK: - Layer Deletion Tests

    @MainActor
    func testRemoveLayer_deletesCollectionsAndRules() async throws {
        let (manager, _) = try await createTestManager()

        // Create collections and rules on custom "work" layer
        let windowCollection = RuleCollection(
            id: UUID(),
            name: "Window Nav",
            summary: "Window navigation",
            category: .custom,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true,
            targetLayer: .custom("work")
        )

        let vimCollection = RuleCollection(
            id: UUID(),
            name: "Vim Nav",
            summary: "Vim navigation",
            category: .navigation,
            mappings: [KeyMapping(input: "j", action: .keystroke(key: "down"))],
            isEnabled: true,
            targetLayer: .custom("vim")
        )

        let baseCollection = RuleCollection(
            id: UUID(),
            name: "Base Nav",
            summary: "Base layer nav",
            category: .custom,
            mappings: [KeyMapping(input: "k", action: .keystroke(key: "up"))],
            isEnabled: true,
            targetLayer: .base
        )

        await manager.replaceCollections([windowCollection, vimCollection, baseCollection])

        // Create custom rules on window layer
        let windowRule1 = CustomRule(input: "a", action: .keystroke(key: "b"), isEnabled: true, targetLayer: .custom("work"))
        let windowRule2 = CustomRule(input: "c", action: .keystroke(key: "d"), isEnabled: true, targetLayer: .custom("work"))
        let vimRule = CustomRule(input: "e", action: .keystroke(key: "f"), isEnabled: true, targetLayer: .custom("vim"))

        await manager.saveCustomRule(windowRule1)
        await manager.saveCustomRule(windowRule2)
        await manager.saveCustomRule(vimRule)

        // Verify initial state
        XCTAssertEqual(manager.ruleCollections.count, 3)
        XCTAssertEqual(manager.customRules.count, 3)

        // Remove window layer
        await manager.removeLayer("work")

        // Verify collections targeting window layer are removed
        XCTAssertEqual(manager.ruleCollections.count, 2)
        XCTAssertFalse(manager.ruleCollections.contains { $0.targetLayer.kanataName == "work" })
        XCTAssertTrue(manager.ruleCollections.contains { $0.name == "Vim Nav" })
        XCTAssertTrue(manager.ruleCollections.contains { $0.name == "Base Nav" })

        // Verify custom rules targeting window layer are removed
        XCTAssertEqual(manager.customRules.count, 1)
        XCTAssertFalse(manager.customRules.contains { $0.targetLayer.kanataName == "work" })
        XCTAssertTrue(manager.customRules.contains { $0.input == "e" && $0.action.outputString == "f" })
    }

    @MainActor
    func testRemoveLayer_persistsChangesToDisk() async throws {
        let (manager, tempDir) = try await createTestManager()

        // Create a custom rule on a custom layer
        let customRule = CustomRule(input: "a", action: .keystroke(key: "b"), isEnabled: true, targetLayer: .custom("test"))
        await manager.saveCustomRule(customRule)

        XCTAssertEqual(manager.customRules.count, 1)

        // Remove the layer
        await manager.removeLayer("test")

        XCTAssertEqual(manager.customRules.count, 0)

        // Create a new store and verify persistence
        let customStore = CustomRulesStore(fileURL: tempDir.appendingPathComponent("CustomRules.json"))
        let loadedRules = await customStore.loadRules()

        XCTAssertEqual(loadedRules.count, 0, "Rules should be persisted to disk after layer removal")
    }

    @MainActor
    func testRemoveLayerLeavesBuiltInLayersAlone() async throws {
        let (manager, _) = try await createTestManager()
        await manager.replaceCollections([
            RuleCollection(name: "Base", summary: "", category: .custom, mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))]),
            RuleCollection(name: "Nav", summary: "", category: .custom, mappings: [], targetLayer: .navigation)
        ])
        let before = manager.ruleCollections
        for name in ["base", "Nav", "launcher"] {
            await manager.removeLayer(name)
        }
        XCTAssertEqual(manager.ruleCollections, before)
        XCTAssertEqual(before.count, 2)
    }

    @MainActor
    func testRemoveLayer_caseInsensitive() async throws {
        let (manager, _) = try await createTestManager()

        // Create collection with lowercase layer name
        let collection = RuleCollection(
            id: UUID(),
            name: "Test",
            summary: "Test collection",
            category: .custom,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true,
            targetLayer: .custom("work")
        )

        await manager.replaceCollections([collection])
        XCTAssertEqual(manager.ruleCollections.count, 1)

        // Remove with different case
        await manager.removeLayer("WORK")

        XCTAssertEqual(manager.ruleCollections.count, 0, "Layer removal should be case-insensitive")
    }

    @MainActor
    func testRemoveLayer_doesNotAffectOtherLayers() async throws {
        let (manager, _) = try await createTestManager()

        // Create collections on different layers
        let collection1 = RuleCollection(
            id: UUID(),
            name: "Window",
            summary: "Window layer",
            category: .custom,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true,
            targetLayer: .custom("work")
        )

        let collection2 = RuleCollection(
            id: UUID(),
            name: "Vim",
            summary: "Vim layer",
            category: .custom,
            mappings: [KeyMapping(input: "j", action: .keystroke(key: "down"))],
            isEnabled: true,
            targetLayer: .custom("vim")
        )

        await manager.replaceCollections([collection1, collection2])

        // Remove window layer
        await manager.removeLayer("work")

        // Vim layer should remain
        XCTAssertEqual(manager.ruleCollections.count, 1)
        XCTAssertTrue(manager.ruleCollections.contains { $0.name == "Vim" })
    }

    @MainActor
    func testDeletingALayerSaysWhatWillGoOrWhatStillUsesIt() async throws {
        let (manager, _) = try await createTestManager()
        let onWork = ["a", "c", "d"].map { CustomRule(input: $0, action: .keystroke(key: "b"), targetLayer: .custom("work")) }
        let collection = RuleCollection(name: "Work", summary: "", category: .custom,
                                        mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))], targetLayer: .custom("work"))
        await manager.replaceCollections([collection])
        for rule in onWork {
            await manager.saveCustomRule(rule)
        }
        let question = await manager.layerDeletionPrompt("work")
        XCTAssertEqual(question, LayerDeletionPrompt(
            layer: "work", title: "Delete the Work layer?",
            message: "Its 4 rules will be deleted too. This can't be undone.", canDelete: true
        ))

        await manager.saveCustomRule(CustomRule(input: "g", action: .activateLayer(name: "work")))
        let refusal = await manager.layerDeletionPrompt("work")
        XCTAssertEqual(refusal, LayerDeletionPrompt(
            layer: "work", title: "Work can't be deleted yet",
            message: "It's still used by the rule for G. Change that first.", canDelete: false
        ))
        // Someone can answer Delete after the rules changed.
        let before = (manager.ruleCollections.map(\.id), manager.customRules.map(\.id))
        let late = await manager.removeLayer("work")
        XCTAssertEqual(late, refusal)
        XCTAssertEqual(manager.ruleCollections.map(\.id), before.0)
        XCTAssertEqual(manager.customRules.map(\.id), before.1)

        await manager.saveCustomRule(CustomRule(input: "k", action: .activateLayer(name: "work"), isEnabled: false))
        let two = await manager.layerDeletionPrompt("work")
        XCTAssertEqual(two.message, "It's still used by the rule for G and the rule for K (turned off). Change those first.")

        for rule in manager.customRules where ["g", "k"].contains(rule.input) {
            _ = await manager.removeCustomRule(id: rule.id)
        }
        let opener = RuleCollection(name: "Openers", summary: "", category: .custom,
                                    mappings: [KeyMapping(input: "p", action: .activateLayer(name: "work"))])
        await manager.addCollection(opener)
        let plural = await manager.layerDeletionPrompt("work")
        XCTAssertEqual(plural.message, "It's still used by the Openers rules. Change those first.")

        let window = await manager.layerDeletionPrompt("window")
        XCTAssertEqual(window.title, "Window can't be deleted")
        XCTAssertFalse(window.canDelete)
    }

    // MARK: - Pack Reconciliation Tests

    /// The saved rules decide. A leftover pack record used to turn the rule back on at launch.
    @MainActor
    func testLaunchKeepsARuleOffAndRecordsItsPackAsOff() async throws {
        let (manager, tempDir) = try await createTestManager()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let packID = PackRegistry.capsLockToEscape.id
        try await manager.installedPackTracker.upsert(InstalledPackRecord(packID: packID, version: "1.0.0"))
        try await manager.ruleCollectionStore.saveCollections(RuleCollectionCatalog().defaultCollections().map {
            var collection = $0
            collection.isEnabled = false
            return collection
        })
        var reloads = 0
        manager.onRulesChanged = { reloads += 1; return ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }

        await manager.bootstrap()

        XCTAssertEqual(reloads, 1)
        let caps = manager.ruleCollections.first { $0.id == RuleCollectionIdentifier.capsLockRemap }
        XCTAssertEqual(caps?.isEnabled, false)
        let isInstalled = await manager.installedPackTracker.isInstalled(packID: packID)
        XCTAssertFalse(isInstalled)
    }

    /// With no saved choice to follow, the pack's record is the best evidence there is.
    @MainActor
    func testLaunchTurnsAPacksRuleOnWhenTheRulesFileLostIt() async throws {
        let (manager, tempDir) = try await createTestManager()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let packID = PackRegistry.capsLockToEscape.id
        try await manager.installedPackTracker.upsert(InstalledPackRecord(packID: packID, version: "1.0.0"))
        try await manager.ruleCollectionStore.saveCollections(
            RuleCollectionCatalog().defaultCollections().filter { $0.id != RuleCollectionIdentifier.capsLockRemap }
        )

        await manager.bootstrap()

        let caps = manager.ruleCollections.first { $0.id == RuleCollectionIdentifier.capsLockRemap }
        XCTAssertEqual(caps?.isEnabled, true)
        let isInstalled = await manager.installedPackTracker.isInstalled(packID: packID)
        XCTAssertTrue(isInstalled)
    }

    @MainActor
    func testBootstrapReconciliation_DoesNotReEnableInstalledPackCollectionWhenItConflicts() async throws {
        let (manager, tempDir) = try await createTestManager()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try await manager.installedPackTracker.upsert(InstalledPackRecord(
            packID: "com.keypath.pack.home-row-mods",
            version: "1.0.0"
        ))

        let defaults = RuleCollectionCatalog().defaultCollections().map { collection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.homeRowArrows { collection.isEnabled = true }
            return collection
        }
        try await manager.ruleCollectionStore.saveCollections(defaults)

        await manager.bootstrap()

        let homeRowMods = try XCTUnwrap(manager.ruleCollections.first {
            $0.id == RuleCollectionIdentifier.homeRowMods
        })
        let homeRowArrows = try XCTUnwrap(manager.ruleCollections.first {
            $0.id == RuleCollectionIdentifier.homeRowArrows
        })

        XCTAssertFalse(
            homeRowMods.isEnabled,
            "Stale installed-pack state must not re-enable Home Row Mods over the explicit Home Row Arrows F-key activator"
        )
        XCTAssertTrue(homeRowArrows.isEnabled)
    }

    @MainActor
    func testBootstrapReconciliation_DoesNotEnableUninstalledPacks() async throws {
        let (manager, tempDir) = try await createTestManager()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Ensure no packs are installed for this collection
        try? await manager.installedPackTracker.remove(packID: "com.keypath.pack.vim-navigation")

        // Save all collections disabled
        var allDisabled = RuleCollectionCatalog().defaultCollections()
        for i in allDisabled.indices {
            allDisabled[i].isEnabled = false
        }
        try await manager.ruleCollectionStore.saveCollections(allDisabled)

        await manager.bootstrap()

        let vimCollection = manager.ruleCollections.first {
            $0.id == RuleCollectionIdentifier.vimNavigation
        }
        XCTAssertFalse(
            vimCollection?.isEnabled == true,
            "Vim Navigation should remain disabled when its pack is not installed"
        )
    }
}
