@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// End-to-end integration test: create a rule collection with a 1→2 remap,
/// generate the kanata config, run it through the simulator, and verify
/// that pressing key 1 outputs key 2.
///
/// Hermeticity (#896): the simulator feature flag is injected as a constant
/// (`simulatorEnabled: { true }` via `SimulatorService.forTesting` and the
/// `LayerKeyMapper` initializer), so this suite never depends on the
/// UserDefaults-backed `FeatureFlags.simulatorAndVirtualKeysEnabled` that other
/// test classes mutate. The simulator binary is resolved with CI's
/// `KEYPATH_BUNDLED_SIMULATOR_OVERRIDE` taking precedence over local candidate
/// paths, so on the self-hosted runner the tests exercise the freshly built,
/// engine-pinned binary instead of stale leftovers in the persistent workspace
/// (the failure class previously diagnosed in #891).
final class RemapEndToEndTests: XCTestCase {
    // MARK: - End-to-End: RuleCollection → Config → Simulator → Verify

    func testRuleCollectionRemapOneToTwo() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        // 1. Create a rule collection with a 1→2 mapping
        let mapping = KeyMapping(input: "1", action: .keystroke(key: "2"))
        let collections = [RuleCollection].collection(
            named: "Test 1→2",
            mappings: [mapping]
        )

        // 2. Generate kanata config from the rule collection
        let config = KanataConfiguration.generateFromCollections(collections)
        XCTAssertTrue(config.contains("(defsrc"), "Generated config must have defsrc")
        XCTAssertTrue(config.contains("(deflayer"), "Generated config must have deflayer")

        // 3. Write config to temp file
        let configPath = try simulatorConfig(config)

        // 4. Run through simulator and get key mapping
        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        try await preflightSimulator(simulatorService, configPath: configPath, simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (layerMapping, report) = try await mapper.getMapping(
            for: "base",
            configPath: configPath,
            layout: .macBookUS
        )
        let diag = diagnostics(simulatorPath: simulatorPath, report: report)

        // 5. Verify: key 1 (keycode 18) outputs key 2
        let key1Info = layerMapping[18]
        XCTAssertNotNil(key1Info, "Key 1 (keycode 18) must be present in the layer mapping — \(diag)")
        XCTAssertEqual(key1Info?.outputKey, "2", "Pressing key 1 must output key 2 — \(diag)")
        XCTAssertEqual(key1Info?.displayLabel, "2", "Display label for key 1 must show 2 — \(diag)")
    }

    func testRuleCollectionRemapRoundTrip() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        // Create multiple remaps and verify all of them
        let mappings = [
            KeyMapping(input: "a", action: .keystroke(key: "b")),
            KeyMapping(input: "1", action: .keystroke(key: "2")),
            KeyMapping(input: "q", action: .keystroke(key: "w"))
        ]
        let collections = [RuleCollection].collection(
            named: "Test Multi-Remap",
            mappings: mappings
        )

        let config = KanataConfiguration.generateFromCollections(collections)
        let configPath = try simulatorConfig(config)

        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        try await preflightSimulator(simulatorService, configPath: configPath, simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (layerMapping, report) = try await mapper.getMapping(
            for: "base",
            configPath: configPath,
            layout: .macBookUS
        )
        let diag = diagnostics(simulatorPath: simulatorPath, report: report)

        // a→b (keycode 0)
        let keyA = layerMapping[0]
        XCTAssertNotNil(keyA, "Key a must be in the mapping — \(diag)")
        XCTAssertEqual(keyA?.outputKey, "b", "Key a must output b — \(diag)")

        // 1→2 (keycode 18)
        let key1 = layerMapping[18]
        XCTAssertNotNil(key1, "Key 1 must be in the mapping — \(diag)")
        XCTAssertEqual(key1?.outputKey, "2", "Key 1 must output 2 — \(diag)")

        // q→w (keycode 12)
        let keyQ = layerMapping[12]
        XCTAssertNotNil(keyQ, "Key q must be in the mapping — \(diag)")
        XCTAssertEqual(keyQ?.outputKey, "w", "Key q must output w — \(diag)")
    }

    func testHeldLayerContinuesAcrossArrowsAndKeepsItsOneShotShortcut() async throws {
        let layer = RuleCollectionLayer.custom("nav_trial")
        let arrows = zip(["h", "j", "k", "l"], ["left", "down", "up", "right"]).map { input, output in
            KeyMapping(input: input, action: .keystroke(key: output))
        }
        let navTrial = RuleCollection(
            id: UUID(), name: "Nav Trial", summary: "", category: .custom,
            mappings: arrows, isEnabled: true, targetLayer: layer,
            momentaryActivator: MomentaryActivator(input: "n", targetLayer: layer, sourceLayer: .navigation),
            configuration: .list
        )
        let tap = KeyAction.keystroke(key: "f")
        let hold = CustomRule(
            input: "f", action: tap,
            behavior: .dualRole(DualRoleBehavior(tapAction: tap, holdAction: .rawKanata("(layer-while-held nav_trial)")))
        )
        let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        let config = KanataConfiguration.generateFromCollections(
            [navTrial, hold.asRuleCollection()], inputs: KanataGenerationInputs(leaderKeyPreference: leader)
        )
        XCTAssertTrue(config.contains("kp-held-beh_base_f XX"))
        XCTAssertTrue(config.contains("(input virtual kp-held-beh_base_f)"))
        let simulatorPath = try SimulatorFixture.requirePath()
        let configPath = try simulatorConfig(config)
        let events = [
            "d:f t:30 u:f t:250",
            "d:f t:250 d:h t:30 u:h t:40 d:j t:30 u:j t:40 d:k t:30 u:k t:40 d:l t:30 u:l t:40 u:f t:250",
            "d:h t:30 u:h t:50",
            "d:spc t:250 u:spc t:50 d:n t:30 u:n t:50 d:h t:30 u:h t:50 d:j t:30 u:j t:100"
        ].joined(separator: " ")
        let simulator = SimulatorService.forTesting(simulatorPath: simulatorPath)
        let result = try await simulator.simulateRaw(simContent: events, configPath: configPath)
        let pressed = result.events.compactMap { event -> String? in
            guard case let .output(_, action, key) = event, action == .press else { return nil }
            return key
        }
        XCTAssertEqual(pressed, ["f", "left", "down", "up", "right", "h", "left", "j"])
        XCTAssertEqual(result.finalLayer, "base")
    }

    // MARK: - Helpers

    /// Run one direct simulation before the real assertions so a broken simulator
    /// binary or unparseable config fails loudly with the underlying error instead
    /// of silently degrading into nil-output fallback mapping entries (#896).
    private func preflightSimulator(
        _ service: SimulatorService,
        configPath: String,
        simulatorPath: String
    ) async throws {
        do {
            _ = try await service.simulateRaw(
                simContent: "d:1 t:50 u:1 t:250",
                configPath: configPath
            )
        } catch {
            XCTFail("Simulator preflight failed (binary: \(simulatorPath)): \(error)")
            throw error
        }
    }

    private func diagnostics(simulatorPath: String, report: SimulationReport?) -> String {
        let failed = report?.failedKeys.map(\.kanataName).joined(separator: ",") ?? "none"
        return "[simulator: \(simulatorPath), failedSimKeys: \(failed)]"
    }
}
