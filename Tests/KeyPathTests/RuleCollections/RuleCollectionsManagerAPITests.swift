@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import XCTest

@MainActor
final class RuleCollectionsManagerAPITests: XCTestCase {
    private func makeManager() throws -> RuleCollectionsManager {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rule-manager-api-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let defaultsSuite = "KeyPathTests.rule-manager-api.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        addTeardownBlock { defaults.removePersistentDomain(forName: defaultsSuite) }
        let collectionStore = RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json"))
        let customRulesStore = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))

        return RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customRulesStore,
            configurationService: ConfigurationService.sessionTestService(
                configDirectory: directory.path,
                ruleCollectionStore: collectionStore,
                customRulesStore: customRulesStore
            ),
            keymapPreferences: defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")),
            notificationCenter: NotificationCenter()
        )
    }

    // MARK: - enabledMappings

    func testEnabledMappings_IncludesEnabledCollections() throws {
        let manager = try makeManager()
        manager.ruleCollections = [
            RuleCollection(
                id: UUID(),
                name: "Enabled",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "a", action: .keystroke(key: "b"), description: "")],
                isEnabled: true,
                icon: "star",
                tags: [],
                targetLayer: .base,
                configuration: .list
            )
        ]
        manager.customRules = []

        let mappings = manager.enabledMappings()
        XCTAssertEqual(mappings.count, 1)
        XCTAssertEqual(mappings[0].input, "a")
    }

    func testEnabledMappings_ExcludesDisabledCollections() throws {
        let manager = try makeManager()
        manager.ruleCollections = [
            RuleCollection(
                id: UUID(),
                name: "Disabled",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "a", action: .keystroke(key: "b"), description: "")],
                isEnabled: false,
                icon: "star",
                tags: [],
                targetLayer: .base,
                configuration: .list
            )
        ]
        manager.customRules = []

        let mappings = manager.enabledMappings()
        XCTAssertTrue(mappings.isEmpty)
    }

    func testEnabledMappings_IncludesEnabledCustomRules() throws {
        let manager = try makeManager()
        manager.ruleCollections = []
        var rule = CustomRule(input: "x", action: .keystroke(key: "y"))
        rule.isEnabled = true
        manager.customRules = [rule]

        let mappings = manager.enabledMappings()
        XCTAssertEqual(mappings.count, 1)
        XCTAssertEqual(mappings[0].input, "x")
    }

    func testEnabledMappings_ExcludesDisabledCustomRules() throws {
        let manager = try makeManager()
        manager.ruleCollections = []
        var rule = CustomRule(input: "x", action: .keystroke(key: "y"))
        rule.isEnabled = false
        manager.customRules = [rule]

        let mappings = manager.enabledMappings()
        XCTAssertTrue(mappings.isEmpty)
    }

    func testEnabledMappings_CombinesCollectionsAndCustomRules() throws {
        let manager = try makeManager()
        manager.ruleCollections = [
            RuleCollection(
                id: UUID(),
                name: "Col",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "a", action: .keystroke(key: "b"), description: "")],
                isEnabled: true,
                icon: "star",
                tags: [],
                targetLayer: .base,
                configuration: .list
            )
        ]
        var rule = CustomRule(input: "c", action: .keystroke(key: "d"))
        rule.isEnabled = true
        manager.customRules = [rule]

        let mappings = manager.enabledMappings()
        XCTAssertEqual(mappings.count, 2)
    }

    // MARK: - makeCustomRule

    func testMakeCustomRule_NewInput_CreatesNew() throws {
        let manager = try makeManager()
        manager.customRules = []

        let rule = manager.makeCustomRule(input: "caps", output: "esc")
        XCTAssertEqual(rule.input, "caps")
        XCTAssertEqual(rule.action, .keystroke(key: "esc"))
        XCTAssertTrue(rule.isEnabled)
    }

    func testMakeCustomRule_ExistingInput_PreservesID() throws {
        let manager = try makeManager()
        let existing = CustomRule(input: "caps", action: .keystroke(key: "tab"))
        manager.customRules = [existing]

        let rule = manager.makeCustomRule(input: "caps", output: "esc")
        XCTAssertEqual(rule.id, existing.id)
        XCTAssertEqual(rule.action, .keystroke(key: "esc"))
    }

    func testMakeCustomRule_CaseInsensitiveMatch() throws {
        let manager = try makeManager()
        let existing = CustomRule(input: "Caps", action: .keystroke(key: "tab"))
        manager.customRules = [existing]

        let rule = manager.makeCustomRule(input: "caps", output: "esc")
        XCTAssertEqual(rule.id, existing.id)
    }

    func testMakeCustomRule_AKeysOtherNameKeepsTheRule() throws {
        let manager = try makeManager()
        let existing = CustomRule(input: "ralt", action: .keystroke(key: "esc"))
        manager.customRules = [existing]

        XCTAssertEqual(manager.makeCustomRule(input: "rightalt", output: "tab").id, existing.id)
    }

    func testMakeCustomRule_RawKanataOutput() throws {
        let manager = try makeManager()
        manager.customRules = []

        let rule = manager.makeCustomRule(input: "a", output: "(multi lctl lsft)")
        XCTAssertEqual(rule.action, .rawKanata("(multi lctl lsft)"))
    }

    // MARK: - getCustomRule

    func testGetCustomRule_Found() throws {
        let manager = try makeManager()
        let existing = CustomRule(input: "caps", action: .keystroke(key: "esc"))
        manager.customRules = [existing]

        let found = manager.getCustomRule(forInput: "caps")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.id, existing.id)
    }

    func testGetCustomRule_CaseInsensitive() throws {
        let manager = try makeManager()
        let existing = CustomRule(input: "Caps", action: .keystroke(key: "esc"))
        manager.customRules = [existing]

        let found = manager.getCustomRule(forInput: "CAPS")
        XCTAssertNotNil(found)
    }

    func testGetCustomRule_FindsARuleSavedUnderTheKeysOtherName() throws {
        let manager = try makeManager()
        let other = CustomRule(input: "rightalt", action: .keystroke(key: "esc"))
        let existing = CustomRule(input: "ralt", action: .keystroke(key: "tab"))
        manager.customRules = [existing]

        XCTAssertEqual(manager.getCustomRule(forInput: "rightalt")?.id, existing.id)
        // The rule saved under the name asked for comes first.
        manager.customRules = [existing, other]
        XCTAssertEqual(manager.getCustomRule(forInput: "rightalt")?.id, other.id)
        XCTAssertNil(manager.getCustomRule(forInput: "lalt"))
    }

    func testGetCustomRule_NotFound() throws {
        let manager = try makeManager()
        manager.customRules = []

        let found = manager.getCustomRule(forInput: "nonexistent")
        XCTAssertNil(found)
    }

    // MARK: - normalizedActivator

    func testNormalizedActivator_WithActivator() throws {
        let manager = try makeManager()
        let collection = RuleCollection(
            id: UUID(),
            name: "Nav",
            summary: "",
            category: .custom,
            mappings: [],
            isEnabled: true,
            icon: "star",
            tags: [],
            targetLayer: .navigation,
            momentaryActivator: MomentaryActivator(input: "space", targetLayer: .navigation),
            configuration: .list
        )

        let result = manager.normalizedActivator(for: collection)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.layer, .navigation)
    }

    func testNormalizedActivator_WithoutActivator() throws {
        let manager = try makeManager()
        let collection = RuleCollection(
            id: UUID(),
            name: "Base",
            summary: "",
            category: .custom,
            mappings: [],
            isEnabled: true,
            icon: "star",
            tags: [],
            targetLayer: .base,
            configuration: .list
        )

        let result = manager.normalizedActivator(for: collection)
        XCTAssertNil(result)
    }

    // MARK: - updateActiveLayerName

    func testUpdateActiveLayerName_SetsCurrentLayerName() throws {
        let manager = try makeManager()
        manager.updateActiveLayerName("nav")
        XCTAssertEqual(manager.currentLayerName, "Nav")
    }

    func testUpdateActiveLayerName_EmptyString_DefaultsToBase() throws {
        let manager = try makeManager()
        manager.updateActiveLayerName("nav")
        manager.updateActiveLayerName("")
        XCTAssertEqual(manager.currentLayerName, "Base")
    }

    func testUpdateActiveLayerName_CallsOnLayerChanged() throws {
        let manager = try makeManager()
        var changedTo: String?
        manager.onLayerChanged = { changedTo = $0 }

        manager.updateActiveLayerName("nav")
        XCTAssertEqual(changedTo, "Nav")
    }

    func testUpdateActiveLayerName_SameValue_DoesNotCallCallback() throws {
        let manager = try makeManager()
        manager.updateActiveLayerName("nav")

        var called = false
        manager.onLayerChanged = { _ in called = true }
        manager.updateActiveLayerName("nav")
        XCTAssertFalse(called)
    }

    // MARK: - switchLayer

    func testSwitchLayer_IsRememberedUntilTheEngineIsBackOnBase() async throws {
        let manager = try makeManager()
        manager.updateActiveLayerName("nav")
        XCTAssertFalse(manager.isOnSwitchedLayer, "a key opened this layer")

        var knownWhenSent = false
        _ = await manager.switchLayer(to: "nav") { _ in
            knownWhenSent = manager.isOnSwitchedLayer
            return .success
        }
        XCTAssertTrue(knownWhenSent, "the engine can report the layer before it answers")
        manager.updateActiveLayerName("win")
        manager.updateActiveLayerName("nav")
        XCTAssertTrue(manager.isOnSwitchedLayer, "a layer held on top doesn't end the switch")
        manager.updateActiveLayerName("base")
        XCTAssertFalse(manager.isOnSwitchedLayer)
    }

    func testSwitchLayer_AnOlderReportOfBaseDoesNotEndIt() async throws {
        let manager = try makeManager()
        // The engine often sends no answer, so a switch that worked can end in a network error.
        _ = await manager.switchLayer(to: "Nav") { _ in
            manager.updateActiveLayerName("base")
            XCTAssertTrue(manager.isOnSwitchedLayer, "this report was older than the switch")
            manager.updateActiveLayerName("nav")
            return .networkError("no answer")
        }
        XCTAssertTrue(manager.isOnSwitchedLayer)
        manager.updateActiveLayerName("base")
        XCTAssertFalse(manager.isOnSwitchedLayer)
    }

    func testSwitchLayer_LeavingBeforeTheAnswerEndsIt() async throws {
        let manager = try makeManager()
        _ = await manager.switchLayer(to: "nav") { _ in
            manager.updateActiveLayerName("nav")
            manager.updateActiveLayerName("base")
            return .networkError("no answer")
        }
        XCTAssertFalse(manager.isOnSwitchedLayer)
    }

    func testSwitchLayer_AnEarlierRefusalDoesNotUndoALaterSwitch() async throws {
        let manager = try makeManager()
        _ = await manager.switchLayer(to: "nope") { _ in
            _ = await manager.switchLayer(to: "nav") { _ in .success }
            return .error("no such layer")
        }
        XCTAssertTrue(manager.isOnSwitchedLayer)
    }

    func testSwitchLayer_TwoOverlappingRefusalsLeaveItAsItWas() async throws {
        let manager = try makeManager()
        var second: Task<Void, Never>?
        _ = await manager.switchLayer(to: "one") { _ in
            let started = self.expectation(description: "the second switch is under way")
            let (answers, answer) = AsyncStream.makeStream(of: Void.self)
            second = Task { @MainActor in
                _ = await manager.switchLayer(to: "two") { _ in
                    started.fulfill()
                    for await _ in answers {
                        break
                    }
                    return .error("no such layer")
                }
            }
            await self.fulfillment(of: [started], timeout: hangLimit)
            Task { @MainActor in answer.yield() }
            return .error("no such layer")
        }
        await second?.value
        XCTAssertFalse(manager.isOnSwitchedLayer)
    }

    func testSwitchLayer_RefusedOrToBaseIsNotASwitch() async throws {
        let manager = try makeManager()
        _ = await manager.switchLayer(to: "nope") { _ in .error("no such layer") }
        XCTAssertFalse(manager.isOnSwitchedLayer)
        _ = await manager.switchLayer(to: "nav") { _ in .success }
        _ = await manager.switchLayer(to: "Base") { _ in .success }
        XCTAssertFalse(manager.isOnSwitchedLayer)
    }
}
