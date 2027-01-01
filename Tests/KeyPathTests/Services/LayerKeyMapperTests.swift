@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

final class LayerKeyMapperTests: XCTestCase {
    // The simulator feature flag is injected as a constant at each construction
    // site (`simulatorEnabled: { true }` / `SimulatorService.forTesting`), so this
    // suite no longer reads or mutates the UserDefaults-backed global flag (#896).

    // MARK: - Simulator-based Tests

    func testSimpleRemap() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        // Config with a simple remap: 1 -> 2
        let config = """
        (defcfg process-unmapped-keys yes)
        (defsrc 1)
        (deflayer base 2)
        """

        let configPath = try simulatorConfig(config)

        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (mapping, _) = try await mapper.getMapping(for: "base", configPath: configPath, layout: .macBookUS)

        // Should have mapping for key 1 (keycode 18)
        let key1Mapping = mapping[18]
        XCTAssertNotNil(key1Mapping, "Should have mapping for key 1")
        XCTAssertEqual(key1Mapping?.displayLabel, "2", "Key 1 should display as 2")
        XCTAssertEqual(key1Mapping?.outputKey, "2", "Output key should be 2")
    }

    func testTapHoldAlias() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        // Config with alias (tap-hold) - simulator needed to resolve this
        // Note: tap-hold with 200ms timeout may not resolve with a quick 50ms tap
        // This test verifies the key is present in the mapping, not the specific output
        let config = """
        (defcfg process-unmapped-keys yes)
        (defalias myesc (tap-hold 200 200 esc lctl))
        (defsrc caps)
        (deflayer base @myesc)
        """

        let configPath = try simulatorConfig(config)

        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (mapping, _) = try await mapper.getMapping(for: "base", configPath: configPath, layout: .macBookUS)

        // Caps Lock (keycode 57) should have some mapping
        // With tap-hold, a 50ms tap may not produce output (waits for timeout)
        // so we just verify the key is tracked
        let capsMapping = mapping[57]
        XCTAssertNotNil(capsMapping, "Should have mapping for caps lock")
        // The display label may be the original key if tap-hold didn't resolve
        // This is expected behavior - complex behaviors need longer simulation times
    }

    func testMultipleRemaps() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        let config = """
        (defcfg process-unmapped-keys yes)
        (defsrc 1 a)
        (deflayer base 2 b)
        """

        let configPath = try simulatorConfig(config)

        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (mapping, _) = try await mapper.getMapping(for: "base", configPath: configPath, layout: .macBookUS)

        // Check 1->2 mapping (keycode 18)
        let key1Mapping = mapping[18]
        XCTAssertNotNil(key1Mapping, "Should have mapping for key 1")
        XCTAssertEqual(key1Mapping?.displayLabel, "2", "Key 1 should display as 2")

        // Check a->b mapping (keycode 0)
        let keyAMapping = mapping[0]
        XCTAssertNotNil(keyAMapping, "Should have mapping for key a")
        XCTAssertEqual(keyAMapping?.displayLabel, "B", "Key a should display as B")
    }

    func testUnchangedKeyNotRemapped() async throws {
        let simulatorPath = try SimulatorFixture.requirePath()

        // Config where key maps to itself (a->a)
        let config = """
        (defcfg process-unmapped-keys yes)
        (defsrc a b)
        (deflayer base a c)
        """

        let configPath = try simulatorConfig(config)

        let simulatorService = SimulatorService.forTesting(simulatorPath: simulatorPath)
        let mapper = LayerKeyMapper(simulatorService: simulatorService, simulatorEnabled: { true })
        let (mapping, _) = try await mapper.getMapping(for: "base", configPath: configPath, layout: .macBookUS)

        // Key a (keycode 0) should NOT be marked as remapped since it maps to itself
        let keyAMapping = mapping[0]
        if let keyAMapping {
            // If it exists, output should be same as input
            XCTAssertEqual(keyAMapping.outputKey?.lowercased(), "a", "Key a maps to itself")
        }

        // Key b (keycode 11) should be remapped to c
        let keyBMapping = mapping[11]
        XCTAssertNotNil(keyBMapping, "Should have mapping for key b")
        XCTAssertEqual(keyBMapping?.displayLabel, "C", "Key b should display as C")
    }

    // MARK: - Labels

    /// A rule's label and the simulator's are compared to tell a tap from a hold, so they must match.
    func testEveryKeyHasOneLabel() async {
        let mapper = LayerKeyMapper()
        for code in UInt16(0) ... 127 where code != 49 {
            let name = KanataKeyCodeMap.overlayName(for: code)
            guard !name.hasPrefix("unknown-"), !name.hasPrefix("intl") else { continue }
            let simulated = await mapper.kanataKeyToDisplayLabel(name)
            XCTAssertEqual(simulated, KeyDisplayFormatter.formatSequence(name), name)
            // The Mapper formats some labels again.
            XCTAssertEqual(KeyDisplayFormatter.format(simulated), simulated, name)
            XCTAssertEqual(KeyDisplayFormatter.formatSequence(simulated), simulated, name)
            // The converter gives Hangul the name of a different key.
            guard name != "hangeul" else { continue }
            let converted = await mapper.kanataKeyToDisplayLabel(KanataKeyConverter.convertToKanataKey(name))
            XCTAssertEqual(converted, simulated, "\(name) by its other name")
        }
    }

    // MARK: - Push-msg Parsing Tests

    func testExtractsURLMappingFromPushMsg() {
        let mapper = LayerKeyMapper()

        XCTAssertEqual(
            mapper.extractURLMapping(from: ["open:github.com"]),
            "github.com"
        )
        XCTAssertEqual(
            mapper.extractURLMapping(from: ["(push-msg \"open:https://example.com/path\")"]),
            "https://example.com/path"
        )
        XCTAssertNil(mapper.extractURLMapping(from: ["launch:Safari"]))
    }

    func testExtractsAppLaunchMappingFromPushMsg() {
        let mapper = LayerKeyMapper()

        XCTAssertEqual(
            mapper.extractAppLaunchMapping(from: ["(push-msg \"launch:com.apple.Safari\")"]),
            "com.apple.Safari"
        )
        XCTAssertEqual(
            mapper.extractAppLaunchMapping(from: ["launch:Obsidian"]),
            "Obsidian"
        )
        XCTAssertEqual(
            mapper.extractAppLaunchMapping(from: ["(push-msg \"keypath://launch/Visual%20Studio%20Code\")"]),
            "Visual Studio Code"
        )
        XCTAssertNil(mapper.extractAppLaunchMapping(from: ["open:github.com"]))
    }

    func testExtractsSystemActionMappingFromPushMsg() {
        let mapper = LayerKeyMapper()

        XCTAssertEqual(
            mapper.extractSystemActionMapping(from: ["(push-msg \"system:spotlight\")"]),
            "spotlight"
        )
        XCTAssertEqual(
            mapper.extractSystemActionMapping(from: ["system:dnd"]),
            "dnd"
        )
        XCTAssertEqual(
            mapper.extractSystemActionMapping(from: ["(push-msg \"keypath://system/notification-center\")"]),
            "notification-center"
        )
        XCTAssertNil(mapper.extractSystemActionMapping(from: ["launch:Safari"]))
    }
}
