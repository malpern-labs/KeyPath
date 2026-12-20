import Foundation
@testable import KeyPathRulesCore
import XCTest

/// ADR-049 step 1: the typed trigger carries the 1.6 left Command shape through
/// the model, storage, CLI export and generator without changing what is generated.
final class KeyTriggerModifiersTests: XCTestCase {
    private let trigger = KeyMapping(
        input: "a", action: .keystroke(key: "b"), triggerModifiers: .leftCommandOptionalShift
    )

    private func config(_ mappings: [KeyMapping]) -> String {
        KanataConfiguration.generateFromCollections(
            [RuleCollection(name: "Test", summary: "", category: .custom, mappings: mappings)], inputs: .empty
        )
    }

    func testGeneratedConfigMatchesTheRawActionShippedIn16() {
        let raw = "(switch ((and (input real lmet) (not (input real rmet) (input real lctl) (input real rctl) "
            + "(input real lalt) (input real ralt)))) (unmod-consume (lmet) b) break () a break)"
        let shipped = KeyMapping(id: trigger.id, input: "a", action: .rawKanata(raw))
        func withoutIdentifiers(_ text: String) -> String {
            text.split(separator: "\n").filter { !$0.contains("UUID") }.joined(separator: "\n")
        }
        XCTAssertEqual(withoutIdentifiers(config([trigger])), withoutIdentifiers(config([shipped])))
        XCTAssertTrue(config([trigger]).contains("act_base_a \(raw)"))
    }

    func testTriggerTheEngineCannotRunLeavesTheKeyAlone() {
        let control = KeyMapping(
            input: "a", action: .keystroke(key: "b"), triggerModifiers: KeyTriggerModifiers(required: ["lctl"])
        )
        XCTAssertFalse(control.triggerModifiers?.isRenderable ?? true)
        let generated = config([control])
        XCTAssertFalse(generated.contains("unmod-consume"))
        // The key maps to itself: it must not become a plain a-to-b remap.
        let plain = config([KeyMapping(input: "a", action: .keystroke(key: "a"))])
        func layers(_ text: String) -> String {
            text.split(separator: "\n").filter { !$0.contains("UUID") }.joined(separator: "\n")
        }
        XCTAssertEqual(layers(generated), layers(plain))
    }

    func testStorageRoundTripAndOlderFilesWithoutTheField() throws {
        let data = try JSONEncoder().encode(trigger)
        XCTAssertEqual(try JSONDecoder().decode(KeyMapping.self, from: data), trigger)

        let plain = try JSONEncoder().encode(KeyMapping(input: "q", action: .keystroke(key: "a")))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("triggerModifiers"))
        XCTAssertNil(try JSONDecoder().decode(KeyMapping.self, from: plain).triggerModifiers)
    }

    func testCLIExportKeepsTheTrigger() throws {
        let exported = CLIExportedMapping(from: trigger)
        let data = try JSONEncoder().encode(exported)
        let restored = try JSONDecoder().decode(CLIExportedMapping.self, from: data).toKeyMapping()
        XCTAssertEqual(restored.triggerModifiers, .leftCommandOptionalShift)
        XCTAssertEqual(restored.action, .keystroke(key: "b"))
    }

    func testCatalogIdentityPreservationKeepsTheTrigger() {
        let regenerated = RuleCollectionCatalog.preservingIdentity(of: [trigger], in: [
            KeyMapping(input: "a", action: .keystroke(key: "b"), triggerModifiers: .leftCommandOptionalShift),
        ])
        XCTAssertEqual(regenerated.first?.id, trigger.id)
        XCTAssertEqual(regenerated.first?.triggerModifiers, .leftCommandOptionalShift)
    }
}
