import Foundation
import KeyPathRulesCore
@preconcurrency import XCTest

/// Handwritten probes of the older `unmod` primitive, which the importer does not
/// emit, followed by the left Command trigger it does emit.
final class KarabinerModifierSimulationTests: XCTestCase {
    private func trace(_ input: String, allowShift: Bool = false) async throws -> String {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let config = try simulatorConfig("""
        (defsrc lmet rmet lctl rctl lalt ralt lsft rsft a b q)
        (deflayer base lmet rmet lctl rctl lalt ralt lsft rsft
          (switch
            ((input real rmet) (input real lctl) (input real rctl)
             (input real lalt) (input real ralt) \(allowShift ? "" : "(input real lsft) (input real rsft)")) a break
            ((input real lmet)) (unmod (lmet) b) break
            () a break)
          b a)
        """)
        let events = input.components(separatedBy: " ").joined(separator: " t:20 ") + " t:200"
        let result = try await simulator.simulateRaw(simContent: events, configPath: config)
        return result.events.compactMap { event -> String? in
            guard case let .output(_, action, key) = event else { return nil }
            return "\(action.symbol)\(key)"
        }.joined(separator: " ")
    }

    func testMatchOnlyAtPhysicalKeyDown() async throws {
        let late = try await trace("d:a d:lmet u:a d:a u:a u:lmet")
        XCTAssertEqual(late, "↓a ↓lmet ↑a ↑lmet ↓b ↑b ↓lmet ↑lmet")
        let right = try await trace("d:rmet d:a u:a u:rmet")
        XCTAssertEqual(right, "↓rmet ↓a ↑a ↑rmet")
        let extra = try await trace("d:lsft d:lmet d:a u:lsft u:a u:lmet")
        XCTAssertEqual(extra, "↓lsft ↓lmet ↓a ↑lsft ↑a ↑lmet")
    }

    func testOptionalShiftAndCommandReleaseOrder() async throws {
        let shift = try await trace("d:lsft d:lmet d:a u:lsft u:a u:lmet", allowShift: true)
        XCTAssertEqual(shift, "↓lsft ↓lmet ↑lmet ↓b ↑lsft ↑b ↓lmet ↑lmet")
        let early = try await trace("d:lmet d:a u:lmet u:a d:q u:q")
        XCTAssertEqual(early, "↓lmet ↑lmet ↓b ↑b ↓a ↑a")
    }

    func testIndependentMappingAfterTwoTaps() async throws {
        let taps = try await trace("d:lmet d:a u:a d:a u:a d:q u:q u:lmet")
        XCTAssertEqual(taps, "↓lmet ↑lmet ↓b ↑b ↓lmet ↑lmet ↓b ↑b ↓lmet ↓a ↑a ↑lmet")
    }

    func testUnmodSuppressesCommandForOverlappingKey() async throws {
        // Characterize the unsafe primitive. A compatible implementation must
        // restore Command before Q emits A, even while B is still held.
        for allowShift in [false, true] {
            let overlap = try await trace("d:lmet d:a d:q u:q u:a u:lmet", allowShift: allowShift)
            XCTAssertEqual(overlap, "↓lmet ↑lmet ↓b ↓a ↑a ↑b ↓lmet ↑lmet")
        }
    }

    // MARK: - Imported left Command trigger

    /// What the importer writes for left Command-A to B (Shift optional) with Q to A.
    static let importedCommandTrigger = #"""
    {"profiles":[{"name":"Default","complex_modifications":{"rules":[{"description":"Command trigger","manipulators":[
        {"type":"basic","from":{"key_code":"a","modifiers":{"mandatory":["left_command"],"optional":["shift"]}},"to":[{"key_code":"b"}]},
        {"type":"basic","from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]}
    ]}]}}]}
    """#

    private func importedTrace(_ input: String) async throws -> String {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let imported = try KarabinerConverterService().convert(data: Data(Self.importedCommandTrigger.utf8), profileIndex: 0)
        XCTAssertTrue(imported.skippedRules.isEmpty)
        let config = try simulatorConfig(KanataConfiguration.generateFromCollections(imported.collections, inputs: .empty))
        let events = input.components(separatedBy: " ").joined(separator: " t:20 ") + " t:200"
        let result = try await simulator.simulateRaw(simContent: events, configPath: config)
        return result.events.compactMap { event -> String? in
            guard case let .output(_, action, key) = event else { return nil }
            return "\(action.symbol)\(key)"
        }.joined(separator: " ")
    }

    /// The rows captured live on 2026-12-19, replayed against the config the
    /// importer generates.
    func testImportedCommandTriggerMatchesTheLiveRows() async throws {
        let rows = [
            ("d:a u:a", "↓a ↑a"),
            ("d:rmet d:a u:a u:rmet", "↓rmet ↓a ↑a ↑rmet"),
            ("d:lmet d:a u:a u:lmet", "↓lmet ↑lmet ↓b ↑b ↓lmet ↑lmet"),
            ("d:lmet d:lsft d:a u:a u:lsft u:lmet", "↓lmet ↓lsft ↑lmet ↓b ↑b ↓lmet ↑lsft ↑lmet"),
            ("d:lmet d:lctl d:a u:a u:lctl u:lmet", "↓lmet ↓lctl ↓a ↑a ↑lctl ↑lmet"),
            ("d:lmet d:ralt d:a u:a u:ralt u:lmet", "↓lmet ↓ralt ↓a ↑a ↑ralt ↑lmet"),
            ("d:lmet d:rmet d:a u:a u:rmet u:lmet", "↓lmet ↓rmet ↓a ↑a ↑rmet ↑lmet"),
            ("d:lmet d:q u:q u:lmet", "↓lmet ↓a ↑a ↑lmet"),
            ("d:a d:lmet u:a d:a u:a u:lmet", "↓a ↓lmet ↑a ↑lmet ↓b ↑b ↓lmet ↑lmet"),
            ("d:lmet d:a u:lmet u:a d:q u:q", "↓lmet ↑lmet ↓b ↑b ↓a ↑a"),
            ("d:lmet d:a u:a d:a u:a d:q u:q u:lmet", "↓lmet ↑lmet ↓b ↑b ↓lmet ↑lmet ↓b ↑b ↓lmet ↓a ↑a ↑lmet"),
            ("d:lmet d:a d:q u:q u:a u:lmet", "↓lmet ↑lmet ↓b ↓lmet ↓a ↑a ↑b ↑lmet"),
        ]
        for (input, expected) in rows {
            let trace = try await importedTrace(input)
            XCTAssertEqual(trace, expected, input)
        }
    }
}
