@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import XCTest

@MainActor
final class RuleCollectionsManagerDependentResolutionTests: XCTestCase {
    func testKeepEnabledAppliesNothing() async throws {
        let manager = try makeManager()
        let provider = layerContentProvider(
            id: uuid(1),
            name: "Function",
            enabled: true
        )
        let consumer = homeRowToggles(
            id: uuid(2),
            name: "Home Row Layer Toggles",
            enabled: true,
            assignments: ["a": "fun", ";": "fun"]
        )
        manager.ruleCollections = [provider, consumer]

        var receivedContext: RuleDependentResolutionContext?
        manager.onDependentResolution = { context in
            receivedContext = context
            return nil
        }
        var regenerationCount = 0
        manager.onBeforeSave = { regenerationCount += 1 }

        let applied = await manager.toggleCollection(
            id: provider.id,
            isEnabled: false,
            bypassOwnershipCheck: true
        )

        XCTAssertFalse(applied)
        XCTAssertEqual(regenerationCount, 0)
        XCTAssertTrue(manager.ruleCollections[id: provider.id]?.isEnabled == true)
        XCTAssertTrue(manager.ruleCollections[id: consumer.id]?.isEnabled == true)

        let context = try XCTUnwrap(receivedContext)
        XCTAssertEqual(context.providerID, provider.id)
        XCTAssertEqual(context.providerName, "Function")
        XCTAssertEqual(context.affectedConsumers.map(\.id), [consumer.id])
        XCTAssertEqual(context.dependents.map(\.dependentCollectionID), [
            consumer.id,
        ])

        let model = RuleDependentResolutionDialogModel(context: context)
        XCTAssertEqual(model.providerName, "Function")
        XCTAssertEqual(model.dependentCount, 1)
        XCTAssertFalse(model.collapseDetails)
        XCTAssertEqual(model.rows.map(\.usageSummary), [
            "Home Row Layer Toggles uses Function for the Fun layer.",
        ])
        XCTAssertEqual(model.rows.flatMap(\.evidence), [
            "2 affected keys: ; and A",
        ])
    }

    /// The Mapper's Turn off: keeping the rule on is an answer, not a failure, and it is asked once.
    func testTurningOffAKeyAsksOnce() async throws {
        let manager = try makeManager()
        let provider = layerContentProvider(id: uuid(1), name: "Function", enabled: true)
        manager.ruleCollections = [provider, homeRowToggles(
            id: uuid(2), name: "Home Row Layer Toggles", enabled: true, assignments: ["a": "fun"]
        )]
        try await manager.configurationService.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: [],
            collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore
        )
        let key = try XCTUnwrap(provider.mappings.first?.input)
        func answer() -> KeyAnswer? {
            SavedRules(collections: manager.ruleCollections, customRules: []).answer(for: key, layer: provider.targetLayer)
        }
        let shown = try XCTUnwrap(answer())
        XCTAssertEqual(shown.reach, .collection(provider.id))
        var asked = 0
        var choice: RuleDependentResolutionChoice?
        manager.onDependentResolution = { _ in
            asked += 1
            return choice
        }

        let kept = await manager.turnOffKey(key, layer: provider.targetLayer, expecting: shown)
        guard case .cancelled = kept else { return XCTFail("\(kept)") }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(answer(), shown)

        choice = .disableAnyway
        let off = await manager.turnOffKey(key, layer: provider.targetLayer, expecting: shown)
        guard case .turnedOff = off else { return XCTFail("\(off)") }
        XCTAssertEqual(asked, 2, "one question for each try")
    }

    func testDisableAnywayAppliesOnlyProviderDisableOnce() async throws {
        let manager = try makeManager()
        let provider = layerContentProvider(
            id: uuid(10),
            name: "Function",
            enabled: true
        )
        let consumer = homeRowToggles(
            id: uuid(11),
            name: "Home Row Layer Toggles",
            enabled: true,
            assignments: ["a": "fun"]
        )
        manager.ruleCollections = [provider, consumer]
        manager.onDependentResolution = { _ in .disableAnyway }

        var regenerationCount = 0
        manager.onBeforeSave = { regenerationCount += 1 }

        let applied = await manager.toggleCollection(
            id: provider.id,
            isEnabled: false,
            bypassOwnershipCheck: true
        )

        XCTAssertTrue(applied)
        XCTAssertEqual(regenerationCount, 1)
        XCTAssertTrue(manager.ruleCollections[id: provider.id]?.isEnabled == false)
        XCTAssertTrue(manager.ruleCollections[id: consumer.id]?.isEnabled == true)
    }

    func testAlternateActiveProviderSuppressesDialog() async throws {
        let manager = try makeManager()
        let first = layerContentProvider(
            id: uuid(20),
            name: "Function",
            enabled: true,
            input: "x"
        )
        let second = layerContentProvider(
            id: uuid(21),
            name: "Custom Function",
            enabled: true,
            input: "z"
        )
        let consumer = homeRowToggles(
            id: uuid(22),
            name: "Home Row Layer Toggles",
            enabled: true,
            assignments: ["a": "fun"]
        )
        manager.ruleCollections = [first, second, consumer]

        var didPrompt = false
        var promptedContext: RuleDependentResolutionContext?
        manager.onDependentResolution = { context in
            didPrompt = true
            promptedContext = context
            return nil
        }

        let result = await manager.toggleCollectionResult(
            id: first.id,
            isEnabled: false,
            bypassOwnershipCheck: true
        )
        let applied = result.success

        XCTAssertTrue(applied, "Mutation failed: \(String(describing: result.error))")
        XCTAssertFalse(didPrompt, "Prompted context: \(String(describing: promptedContext))")
        XCTAssertTrue(manager.ruleCollections[id: first.id]?.isEnabled == false)
        XCTAssertTrue(manager.ruleCollections[id: second.id]?.isEnabled == true)
    }

    func testManyDependentsProduceDeterministicCollapsedRows() async throws {
        let manager = try makeManager()
        let provider = layerContentProvider(
            id: uuid(30),
            name: "Function",
            enabled: true
        )
        let consumers = [
            homeRowToggles(
                id: uuid(31),
                name: "Alpha",
                enabled: true,
                assignments: ["a": "fun"]
            ),
            homeRowToggles(
                id: uuid(32),
                name: "Bravo",
                enabled: true,
                assignments: ["s": "fun"]
            ),
            homeRowToggles(
                id: uuid(33),
                name: "Charlie",
                enabled: true,
                assignments: ["d": "fun"]
            ),
            homeRowToggles(
                id: uuid(34),
                name: "Delta",
                enabled: true,
                assignments: ["f": "fun"]
            ),
        ]
        manager.ruleCollections = [provider] + consumers

        var receivedContext: RuleDependentResolutionContext?
        manager.onDependentResolution = { context in
            receivedContext = context
            return nil
        }

        _ = await manager.toggleCollection(
            id: provider.id,
            isEnabled: false,
            bypassOwnershipCheck: true
        )

        let model = try XCTUnwrap(receivedContext.map(
            RuleDependentResolutionDialogModel.init(context:)
        ))
        XCTAssertEqual(model.dependentCount, 4)
        XCTAssertTrue(model.collapseDetails)
        XCTAssertEqual(model.rows.map(\.usageSummary), [
            "Alpha uses Function for the Fun layer.",
            "Bravo uses Function for the Fun layer.",
            "Charlie uses Function for the Fun layer.",
            "Delta uses Function for the Fun layer.",
        ])
    }

    func testCustomRuleProviderUsesSameReverseConfirmation() async throws {
        let manager = try makeManager()
        let provider = CustomRule(
            id: uuid(40),
            title: "My Function Layer",
            input: "x",
            action: .keystroke(key: "y"),
            isEnabled: true,
            targetLayer: .custom("fun")
        )
        let consumer = homeRowToggles(
            id: uuid(41),
            name: "Home Row Layer Toggles",
            enabled: true,
            assignments: ["a": "fun"]
        )
        manager.customRules = [provider]
        manager.ruleCollections = [consumer]

        var receivedProviderName: String?
        manager.onDependentResolution = { context in
            receivedProviderName = context.providerName
            return nil
        }

        await manager.toggleCustomRule(id: provider.id, isEnabled: false)

        XCTAssertEqual(receivedProviderName, "My Function Layer")
        XCTAssertTrue(manager.customRules.first?.isEnabled == true)
    }

    func testFailedDisableRestoresProviderAndDependentState() async throws {
        // Disabling Leader leaves unrelated activators intact. Fail the save
        // explicitly instead of relying on an accidental key collision.
        let manager = try makeManager(synchronizePreferences: { _ in false })
        manager.preferencesService.leaderKeyPreference = .init(key: "space", targetLayer: .navigation, enabled: true)
        var failures: [String] = []
        manager.onError = { failures.append($0) }

        var leader = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections().first {
                $0.id == RuleCollectionIdentifier.leaderKey
            }
        )
        leader.isEnabled = true

        let dependent = RuleCollection(
            id: uuid(50),
            name: "Navigation Consumer",
            summary: "Test",
            category: .custom,
            mappings: [
                KeyMapping(input: "x", action: .keystroke(key: "y")),
            ],
            isEnabled: true,
            targetLayer: .custom("fun"),
            momentaryActivator: MomentaryActivator(
                input: "f",
                targetLayer: .custom("fun"),
                sourceLayer: .navigation
            ),
            configuration: .list
        )
        let navigationMapping = RuleCollection(
            id: uuid(51),
            name: "Navigation Space Mapping",
            summary: "Test",
            category: .custom,
            mappings: [
                KeyMapping(input: "space", action: .keystroke(key: "q")),
            ],
            isEnabled: true,
            targetLayer: .navigation,
            configuration: .list
        )
        manager.ruleCollections = [leader, dependent, navigationMapping]
        manager.onDependentResolution = { _ in .disableAnyway }

        var regenerationCount = 0
        manager.onBeforeSave = { regenerationCount += 1 }

        let applied = await manager.toggleCollection(
            id: leader.id,
            isEnabled: false,
            bypassOwnershipCheck: true
        )

        XCTAssertFalse(applied)
        XCTAssertEqual(
            regenerationCount,
            1,
            "A failed save must not regenerate a rollback revision"
        )
        XCTAssertFalse(failures.isEmpty)
        XCTAssertTrue(manager.preferencesService.leaderKeyPreference.enabled)
        XCTAssertTrue(manager.ruleCollections[id: leader.id]?.isEnabled == true)
        XCTAssertEqual(
            manager.ruleCollections[id: dependent.id]?.momentaryActivator?.input,
            "f"
        )
        XCTAssertTrue(
            manager.ruleCollections[id: navigationMapping.id]?.isEnabled == true
        )
    }

    private func makeManager(
        synchronizePreferences: @escaping @Sendable (RecoverableRuleWrite.PreferenceDefaults) -> Bool = { $0.value.synchronize() }
    ) throws -> RuleCollectionsManager {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dependent-resolution-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let defaultsSuite = "KeyPathTests.dependent-resolution.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        addTeardownBlock { defaults.removePersistentDomain(forName: defaultsSuite) }
        let installedPackTracker = InstalledPackTracker(
            fileURL: directory.appendingPathComponent("installed-packs.json")
        )
        let collectionStore = RuleCollectionStore(
            fileURL: directory.appendingPathComponent("RuleCollections.json")
        )
        let customRulesStore = CustomRulesStore(
            fileURL: directory.appendingPathComponent("CustomRules.json")
        )

        return RuleCollectionsManager(
            ruleCollectionStore: collectionStore,
            customRulesStore: customRulesStore,
            configurationService: ConfigurationService.sessionTestService(
                configDirectory: directory.path,
                ruleCollectionStore: collectionStore,
                customRulesStore: customRulesStore,
                synchronizePreferences: synchronizePreferences
            ),
            keymapPreferences: defaults,
            preferencesService: PreferencesService(leaderDefaults: defaults, defaults: defaults),
            installedPackTracker: installedPackTracker
        )
    }

    private func homeRowToggles(
        id: UUID,
        name: String,
        enabled: Bool,
        assignments: [String: String]
    ) -> RuleCollection {
        RuleCollection(
            id: id,
            name: name,
            summary: "Test",
            category: .custom,
            mappings: [],
            isEnabled: enabled,
            configuration: .homeRowLayerToggles(HomeRowLayerTogglesConfig(
                enabledKeys: Set(assignments.keys),
                layerAssignments: assignments
            ))
        )
    }

    private func layerContentProvider(
        id: UUID,
        name: String,
        enabled: Bool,
        input: String = "x"
    ) -> RuleCollection {
        RuleCollection(
            id: id,
            name: name,
            summary: "Test",
            category: .custom,
            mappings: [
                KeyMapping(input: input, action: .keystroke(key: "y")),
            ],
            isEnabled: enabled,
            targetLayer: .custom("fun"),
            configuration: .list
        )
    }

    private func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(
            format: "00000000-0000-0000-0000-%012d",
            value
        ))!
    }
}

private extension [RuleCollection] {
    subscript(id id: UUID) -> RuleCollection? {
        first { $0.id == id }
    }
}
