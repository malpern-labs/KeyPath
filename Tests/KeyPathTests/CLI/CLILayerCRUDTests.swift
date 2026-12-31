import ArgumentParser
@testable import KeyPathAppKit
@testable import KeyPathCLI
@testable import KeyPathCLICommon
@testable import KeyPathCLISupport
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CLILayerCRUDTests: XCTestCase {
    private var facade: CollectionsFacade!
    private var fixture: CLIStoreFixture!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try CLIStoreFixture()
        facade = CollectionsFacade(store: fixture.collections)
    }

    override func tearDown() async throws {
        facade = nil
        try fixture?.remove()
        fixture = nil
        try await super.tearDown()
    }

    // MARK: - listDefinedLayers

    func testListDefinedLayersIncludesBase() async {
        let layers = await facade.listDefinedLayers()
        XCTAssertTrue(layers.contains("base"))
    }

    func testListDefinedLayersIncludesNewLayer() async throws {
        _ = try await facade.createLayer(name: "vim")
        let layers = await facade.listDefinedLayers()
        XCTAssertTrue(layers.contains("vim"))
    }

    // MARK: - createLayer

    func testLayerCreateCreatesCollection() async throws {
        let collection = try await facade.createLayer(name: "vim")
        XCTAssertEqual(collection.name, "vim Layer")
        XCTAssertTrue(collection.isEnabled)

        let collections = await fixture.collections.loadCollections()
        let created = collections.first(where: { $0.id.uuidString == collection.id })
        XCTAssertNotNil(created)
        XCTAssertEqual(created?.targetLayer.kanataName, "vim")
        XCTAssertEqual(created?.category, .layers)
    }

    // MARK: - Deleting and renaming

    private func packs<R: Sendable>(_ body: @escaping @Sendable (PacksFacade) async throws -> R) async throws -> R {
        try await CLIConfigurationOperation.run(configDirectory: fixture.directory.path) { try await body($0.packs) }
    }

    private func rule(_ input: String, on layer: RuleCollectionLayer, action: KeyAction = .keystroke(key: "b")) -> CustomRule {
        CustomRule(input: input, action: action, targetLayer: layer)
    }

    private func work(activator: MomentaryActivator? = nil) -> RuleCollection {
        RuleCollection(name: "Work", summary: "", category: .custom, mappings: [], targetLayer: .custom("work"), momentaryActivator: activator)
    }

    private func files() async throws -> [Data?] {
        let urls = await [fixture.collections.persistenceURL, fixture.rules.persistenceURL]
        return urls.map { try? Data(contentsOf: $0) }
    }

    private func assertRefused(
        _ expected: String, _ body: @escaping @Sendable (PacksFacade) async throws -> CLILayerChange
    ) async throws {
        let before = try await files()
        do {
            _ = try await packs(body)
            XCTFail("Not refused: \(expected)")
        } catch { XCTAssertTrue("\(error.localizedDescription) \(error)".contains(expected), "\(error)") }
        let after = try await files()
        XCTAssertEqual(after, before)
    }

    func testDeletingALayerDeletesItsCollectionsAndCustomRules() async throws {
        try await fixture.collections.saveCollections([work()])
        try await fixture.rules.saveRules([rule("a", on: .custom("work")), rule("c", on: .base)])
        let change = try await packs { try await $0.deleteLayer("Work") }
        XCTAssertEqual(change, CLILayerChange(collections: 1, rules: 1))
        let layers = await facade.listDefinedLayers()
        XCTAssertFalse(layers.contains("work"))
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules.map(\.input), ["c"])
    }

    func testBuiltInLayersCannotBeDeletedOrRenamed() async throws {
        try await fixture.collections.saveCollections([work()])
        try await fixture.rules.saveRules([rule("a", on: .base), rule("c", on: .navigation)])
        for name in ["base", "Base", "nav", "navigation", "launcher"] {
            try await assertRefused("built-in") { try await $0.deleteLayer(name) }
            try await assertRefused("built-in") { try await $0.renameLayer(name, to: "other") }
            try await assertRefused("built-in") { try await $0.renameLayer("work", to: name) }
        }
    }

    func testRenamingALayerMovesItsCollectionsActivatorsAndCustomRules() async throws {
        let into = MomentaryActivator(input: "w", targetLayer: .custom("work"), sourceLayer: .navigation)
        let onward = RuleCollection(
            name: "Onward", summary: "", category: .custom, mappings: [], targetLayer: .custom("deep"),
            momentaryActivator: MomentaryActivator(input: "d", targetLayer: .custom("deep"), sourceLayer: .custom("work"))
        )
        try await fixture.collections.saveCollections([work(activator: into), onward])
        try await fixture.rules.saveRules([rule("a", on: .custom("work"))])
        let change = try await packs { try await $0.renameLayer("work", to: "Office") }
        XCTAssertEqual(change, CLILayerChange(collections: 1, rules: 1))

        let saved = try await fixture.collections.loadCollectionsForEditing()
        let moved = try XCTUnwrap(saved.first { $0.name == "Work" })
        XCTAssertEqual(moved.targetLayer, .custom("office"))
        XCTAssertEqual(moved.momentaryActivator?.targetLayer, .custom("office"))
        XCTAssertEqual(saved.first { $0.name == "Onward" }?.momentaryActivator?.sourceLayer, .custom("office"))
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules.map(\.targetLayer), [.custom("office")])
    }

    func testALayerThatSomethingElseUsesIsLeftAlone() async throws {
        try await fixture.collections.saveCollections([work()])
        for action in [KeyAction.activateLayer(name: "work"), .rawKanata("(layer-while-held work)"), .rawKanata("(release-layer work)")] {
            try await fixture.rules.saveRules([rule("a", on: .base, action: action)])
            try await assertRefused("custom rule for 'a'") { try await $0.renameLayer("work", to: "office") }
            try await assertRefused("custom rule for 'a'") { try await $0.deleteLayer("work") }
        }
        // The same word somewhere that is not a layer does not count.
        try await fixture.rules.saveRules([rule("a", on: .base, action: .rawKanata("(layer-while-held workshop)"))])
        _ = try await packs { try await $0.renameLayer("work", to: "office") }
    }

    func testRenameIsRefusedWhileAnAppRuleUsesTheOldName() async throws {
        try await fixture.collections.saveCollections([work()])
        let keymap = AppKeymap(
            mapping: AppKeyMapping(bundleIdentifier: "com.example.app", displayName: "Example", virtualKeyName: "vk_example"),
            overrides: [AppKeyOverride(inputKey: "j", action: .activateLayer(name: "work"))]
        )
        let store = AppKeymapStore(fileURL: fixture.directory.appendingPathComponent("AppKeymaps.json"))
        try await store.encodedKeymaps([keymap]).write(to: store.persistenceURL)
        try await assertRefused("app rules for 'Example'") { try await $0.renameLayer("work", to: "office") }
    }

    func testRenameDoesNotMergeLayersOrTakeABadName() async throws {
        try await fixture.collections.saveCollections([work()])
        try await fixture.rules.saveRules([rule("a", on: .custom("office"))])
        try await assertRefused("already a layer") { try await $0.renameLayer("work", to: "office") }
        try await assertRefused("can't be a layer name") { try await $0.renameLayer("work", to: "my layer") }
    }

    func testALayerThatAPackUsesIsLeftAlone() async throws {
        let id = "com.keypath.pack.chord-groups"
        var owned = rule("a", on: .custom("work"))
        owned.packSource = id
        try await fixture.rules.saveRules([owned])
        let tracker = InstalledPackTracker(fileURL: fixture.directory.appendingPathComponent("installed-packs.json"))
        try await tracker.upsert(InstalledPackRecord(packID: id, version: "1.0.0"))
        try await assertRefused("belongs to the pack") { try await $0.deleteLayer("work") }
        try await assertRefused("belongs to the pack") { try await $0.renameLayer("work", to: "office") }
    }

    func testAnUnknownLayerChangesNothing() async throws {
        let before = try await files()
        let none = CLILayerChange(collections: 0, rules: 0)
        let deleted = try await packs { try await $0.deleteLayer("nosuch") }
        let renamed = try await packs { try await $0.renameLayer("nosuch", to: "other") }
        XCTAssertEqual([deleted, renamed], [none, none])
        let after = try await files()
        XCTAssertEqual(after, before)
    }

    func testLayersOfKeyPathsOwnCollectionsAreLeftAlone() async throws {
        try await fixture.collections.saveCollections(RuleCollectionCatalog().defaultCollections())
        for name in ["window", "num", "vallack-nav"] {
            try await assertRefused("belongs to KeyPath's") { try await $0.deleteLayer(name) }
            try await assertRefused("belongs to KeyPath's") { try await $0.renameLayer(name, to: "other") }
        }
    }

    func testCollectionSettingsThatNameTheLayerCountAsUsingIt() async throws {
        var toggles = HomeRowLayerTogglesConfig()
        toggles.layerAssignments = ["a": "work"]
        let homeRow = RuleCollection(name: "Home", summary: "", category: .custom, mappings: [], isEnabled: false,
                                     configuration: .homeRowLayerToggles(toggles))
        try await fixture.collections.saveCollections([work(), homeRow])
        try await assertRefused("the collection 'Home' (off)") { try await $0.renameLayer("work", to: "office") }
        try await assertRefused("the collection 'Home' (off)") { try await $0.deleteLayer("work") }
        // layerToggleMode holds "toggle", which is not a layer.
        toggles.layerAssignments = [:]
        let free = RuleCollection(name: "Home", summary: "", category: .custom, mappings: [], isEnabled: false,
                                  configuration: .homeRowLayerToggles(toggles))
        try LayerEdit.refuseIfStillUsed("toggle", collections: [free], rules: [], others: others())
    }

    private func others(
        leader: LeaderKeyPreference = .default, packs: [InstalledPackRecord] = [], snapshots: [PackCollectionSnapshot] = []
    ) -> LayerEdit.OtherSources {
        LayerEdit.OtherSources(appKeymaps: [], leader: leader, packs: packs, packSnapshots: snapshots)
    }

    func testTheLeaderKeyAndSettingsAPackWillPutBackCountAsUsingTheLayer() throws {
        var leader = LeaderKeyPreference.default
        leader.targetLayer = .custom("work")
        let id = "com.keypath.pack.chord-groups"
        let snapshot = PackCollectionSnapshot(packID: id, entries: [
            .init(collectionID: UUID(), wasEnabled: true, configurationJSON: Data(#"{"config":{"layerAssignments":{"d":"work"}}}"#.utf8)),
        ])
        var record = InstalledPackRecord(packID: id, version: "1.0.0")
        record.managedCollectionSnapshot = snapshot
        for (expected, sources) in [
            ("Leader key", others(leader: leader)), ("will put back", others(packs: [record])), ("will put back", others(snapshots: [snapshot])),
        ] {
            XCTAssertThrowsError(try LayerEdit.refuseIfStillUsed("work", collections: [], rules: [], others: sources)) {
                XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription)
            }
        }
        XCTAssertNoThrow(try LayerEdit.refuseIfStillUsed("office", collections: [], rules: [], others: others(leader: leader, packs: [record])))
    }

    func testTheCommandsReportWhatHappened() async throws {
        try await fixture.collections.saveCollections([work()])
        func exit(_ run: @escaping @Sendable (CLIConfigurationOperation) async throws -> Void) async throws -> ExitCode? {
            do { try await CLIConfigurationOperation.run(configDirectory: fixture.directory.path, run); return nil }
            catch let code as ExitCode { return code }
        }
        let rename = try LayerRename.parse(["work", "office", "--json"])
        let delete = try LayerDelete.parse(["office", "--json"])
        let base = try LayerDelete.parse(["base", "--json"])
        let refused = try await exit { try await base.run(operation: $0) }
        XCTAssertEqual(refused, CLIExitCode.validation.exitCode)
        let renamed = try await exit { try await rename.run(operation: $0) }
        XCTAssertNil(renamed)
        let deleted = try await exit { try await delete.run(operation: $0) }
        XCTAssertNil(deleted)
        let missing = try await exit { try await delete.run(operation: $0) }
        XCTAssertEqual(missing, CLIExitCode.notFound.exitCode)
    }

    func testDamagedFilesAreLeftAlone() async throws {
        let apps = fixture.directory.appendingPathComponent("AppKeymaps.json")
        for url in await [fixture.collections.persistenceURL, fixture.rules.persistenceURL, apps] {
            if url == apps { try await fixture.collections.saveCollections([work()]) }
            try Data("{ damaged".utf8).write(to: url)
            try await assertRefused(url.lastPathComponent) { try await $0.deleteLayer("work") }
            try await assertRefused(url.lastPathComponent) { try await $0.renameLayer("work", to: "office") }
            try FileManager.default.removeItem(at: url)
        }
    }
}
