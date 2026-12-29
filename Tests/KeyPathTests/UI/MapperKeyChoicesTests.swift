@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class MapperKeyChoicesTests: XCTestCase {
    func testChoiceSentenceNamesTheSideOfAModifier() {
        for pair in [("lalt", "ralt"), ("lmet", "rmet"), ("lctl", "rctl"), ("lsft", "rsft")] {
            XCTAssertNotNil(MapperKeyChoices.modifierName(pair.0))
            XCTAssertNotNil(MapperKeyChoices.modifierName(pair.1))
            XCTAssertNotEqual(MapperKeyChoices.modifierName(pair.0), MapperKeyChoices.modifierName(pair.1))
        }
        XCTAssertNil(MapperKeyChoices.modifierName("tab"))
    }

    func testDisabledShiftRuleDropsThePresetFromTheClick() {
        let rule = CustomRule(input: "a", action: .keystroke(key: "a"), shiftedOutput: "tab", isEnabled: false)
        let mapper = MapperViewModel()
        mapper.applyShiftedOutputPreset(rule.shiftedOutput)
        XCTAssertEqual(mapper.currentShiftedOutputKanataString(), "tab")
        mapper.applyExistingBehavior(rule, for: "a")
        XCTAssertNil(mapper.currentShiftedOutputKanataString())
    }

    func testTurnedOffRuleDoesNotOfferAnInactiveHoldForEditing() {
        let tap = KeyAction.keystroke(key: "z")
        let rule = CustomRule(
            input: "z", action: tap, isEnabled: false,
            behavior: .dualRole(DualRoleBehavior(tapAction: tap, holdAction: .keystroke(key: "lalt")))
        )
        let mapper = MapperViewModel()
        mapper.inputLabel = "Z"
        mapper.applyExistingBehavior(rule, for: "z")
        XCTAssertTrue(mapper.holdAction.isEmpty)
        var enabled = rule
        enabled.isEnabled = true
        mapper.applyExistingBehavior(enabled, for: "z")
        XCTAssertEqual(mapper.holdAction, "lalt")
    }
}
