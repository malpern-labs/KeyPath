@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

final class MapperBehaviorRowsTests: XCTestCase {
    private typealias Rows = MapperBehaviorRows

    private func kinds(_ model: Rows) -> [Rows.Kind] {
        model.rows.map(\.kind)
    }

    private func reason(_ model: Rows, _ kind: Rows.Kind) -> String?? {
        model.additions.first { $0.kind == kind }.map(\.unavailableReason)
    }

    func testUnchangedKeyShowsOnlyTapAndOffersEveryAdditionButTriple() {
        let model = Rows(tap: "F", hold: "", doubleTap: "", tripleTap: "", selected: .tap)
        XCTAssertEqual(kinds(model), [.tap])
        XCTAssertEqual(reason(model, .hold), .some(nil))
        XCTAssertEqual(reason(model, .multiTap(2)), .some(nil))
        XCTAssertNotNil(reason(model, .multiTap(3)) ?? nil, "Triple Tap needs a Double Tap first")
    }

    func testChoosingHoldShowsADraftRowBesideTheRealTap() {
        let model = Rows(tap: "⎋", hold: "", doubleTap: "", tripleTap: "", selected: .hold)
        XCTAssertEqual(model.rows, [.init(kind: .tap, action: "⎋"), .init(kind: .hold, action: "")])
    }

    func testHoldBlocksMultiTapAndIsNotOfferedTwice() {
        let model = Rows(tap: "F", hold: "⌃", doubleTap: "", tripleTap: "", selected: .tap)
        XCTAssertEqual(kinds(model), [.tap, .hold])
        XCTAssertFalse(model.additions.contains { $0.kind == .hold })
        XCTAssertNotNil(reason(model, .multiTap(2)) ?? nil)
        XCTAssertNotNil(reason(model, .multiTap(3)) ?? nil)
    }

    func testDoubleTapBlocksHoldAndUnlocksTriple() {
        let model = Rows(tap: "F", hold: "", doubleTap: "⇥", tripleTap: "", selected: .tap)
        XCTAssertEqual(kinds(model), [.tap, .multiTap(2)])
        XCTAssertNotNil(reason(model, .hold) ?? nil)
        XCTAssertEqual(reason(model, .multiTap(3)), .some(nil))
    }

    /// The side panel's rule list names keys as the keycaps do, never by an internal name.
    @MainActor
    func testRuleListNamesKeysAsKeycapsDo() {
        for (key, label) in [("ralt", "⌥"), ("lmet", "⌘"), ("caps", "⇪"), ("d", "D"), ("f13", "F13")] {
            XCTAssertEqual(KeyAction.keystroke(key: key).ruleListLabel, label, key)
            XCTAssertEqual(Rows.label(for: key), label, key)
        }
        XCTAssertEqual(KeyAction.keystroke(key: "C-c").ruleListLabel, "⌃C")
        XCTAssertEqual(Rows.inputLabel(for: "ralt"), "Right ⌥")
        XCTAssertEqual(Rows.inputLabel(for: "lalt"), "⌥")
        XCTAssertEqual(Rows.inputLabel(for: "d"), "D")
    }

    func testEverythingSetOffersNothingMoreExceptBlockedHold() {
        let model = Rows(tap: "F", hold: "", doubleTap: "⇥", tripleTap: "⏎", selected: .multiTap(3))
        XCTAssertEqual(kinds(model), [.tap, .multiTap(2), .multiTap(3)])
        XCTAssertEqual(model.additions.map(\.kind), [.hold])
    }

    func testDoubleTapCannotBeRemovedBeforeTripleTap() {
        let both = Rows(tap: "F", hold: "", doubleTap: "⇥", tripleTap: "⏎", selected: .tap)
        XCTAssertNotNil(both.rows[1].removalRefusal)
        XCTAssertNil(both.rows[2].removalRefusal)
        let one = Rows(tap: "F", hold: "", doubleTap: "⇥", tripleTap: "", selected: .tap)
        XCTAssertNil(one.rows[1].removalRefusal)
    }

    func testAppRulesAndMacrosOfferNoAdditions() {
        for (scoped, macro) in [(true, false), (false, true)] {
            let model = Rows(tap: "F", hold: "⌃", doubleTap: "", tripleTap: "", selected: .tap, isAppScoped: scoped, hasMacroOrCombo: macro)
            XCTAssertEqual(kinds(model), [.tap])
            XCTAssertTrue(model.additions.allSatisfy { $0.unavailableReason != nil })
        }
    }
}
