import KeyPathRulesCore
@preconcurrency import XCTest

/// Handwritten backend probes. Restricted imports must remain disabled until
/// the output of an overlapping shortcut retains its own modifiers.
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
}
