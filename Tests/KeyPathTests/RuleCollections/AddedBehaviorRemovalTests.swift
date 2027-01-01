import KeyPathRulesCore
import XCTest

/// Taking one added behavior off a rule must leave everything else as saved.
final class AddedBehaviorRemovalTests: XCTestCase {
    private func dance(_ actions: [String]) -> MappingBehavior {
        .tapOrTapDance(.tapDance(TapDanceBehavior(windowMs: 240, steps: actions.enumerated().map {
            TapDanceStep(label: "\($0.offset + 1)", action: .keystroke(key: $0.element))
        })))
    }

    private func holdRule(tap: String, shifted: String? = nil, pack: String? = nil) -> CustomRule {
        CustomRule(
            title: "Mine", input: "f", action: .keystroke(key: tap), shiftedOutput: shifted, notes: "note",
            behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: tap), holdAction: .keystroke(key: "lctl"))),
            packSource: pack
        )
    }

    func testRemovingHoldKeepsACustomTapAndTheRestOfTheRule() {
        let rule = holdRule(tap: "esc")
        var expected = rule
        expected.behavior = nil
        XCTAssertEqual(rule.removing(.hold), .update(expected))
    }

    func testRemovingHoldFromAPlainKeyLeavesNoRule() {
        XCTAssertEqual(holdRule(tap: "f").removing(.hold), .delete)
    }

    func testRemovingHoldKeepsKeysTypedInTheirOwnOrder() {
        var rule = holdRule(tap: "k j")
        rule.input = "j k"
        var expected = rule
        expected.behavior = nil
        XCTAssertEqual(rule.removing(.hold), .update(expected))
    }

    /// Without a rule, a key on another layer falls through to its Base mapping.
    func testRemovingTheLastBehaviorOnAnotherLayerKeepsWhatTapTypes() throws {
        let base = CustomRule(input: "f", action: .keystroke(key: "x"))
        var hold = holdRule(tap: "f")
        hold.targetLayer = .navigation
        var doubleTap = hold
        doubleTap.behavior = dance(["f", "tab"])

        for (rule, added) in [(hold, AddedBehavior.hold), (doubleTap, .multiTap(2))] {
            guard case let .update(updated) = rule.removing(added) else {
                XCTFail("\(added): the key would type its Base mapping instead of f")
                continue
            }
            XCTAssertNil(updated.behavior)
            XCTAssertEqual(updated.action, .keystroke(key: "f"))
            XCTAssertTrue(try navigationKeys([base, updated]).contains("f"))
        }

        // The check above means something: with no rule for f, nothing on the layer types it.
        let other = CustomRule(input: "g", action: .keystroke(key: "h"), targetLayer: .navigation)
        XCTAssertFalse(try navigationKeys([base, other]).contains("f"))
    }

    private func navigationKeys(_ rules: [CustomRule]) throws -> [String] {
        let config = KanataConfiguration.generateFromCollections(rules.asRuleCollections())
        let layer = try XCTUnwrap(config.components(separatedBy: "(deflayer nav").dropFirst().first, config)
        return layer.components(separatedBy: "\n)")[0].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    func testShiftOutputKeepsAnOtherwisePlainRule() {
        guard case let .update(rule) = holdRule(tap: "f", shifted: "g").removing(.hold) else {
            return XCTFail("the Shift output was dropped")
        }
        XCTAssertEqual(rule.shiftedOutput, "g")
        XCTAssertNil(rule.behavior)
    }

    func testRemovingTripleTapKeepsDoubleTapAndItsTiming() {
        let rule = CustomRule(input: "f", action: .keystroke(key: "f"), behavior: dance(["f", "tab", "ret"]))
        var expected = rule
        expected.behavior = dance(["f", "tab"])
        XCTAssertEqual(rule.removing(.multiTap(3)), .update(expected))
    }

    func testDoubleTapCannotGoWhileTripleTapIsSet() {
        let rule = CustomRule(input: "f", action: .keystroke(key: "f"), behavior: dance(["f", "tab", "ret"]))
        XCTAssertEqual(rule.removing(.multiTap(2)), .blockedByLaterTap)
    }

    func testRemovingTheOnlyDoubleTapRestoresTheTap() {
        let plain = CustomRule(input: "f", action: .keystroke(key: "f"), behavior: dance(["f", "tab"]))
        XCTAssertEqual(plain.removing(.multiTap(2)), .delete)

        let custom = CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: dance(["esc", "tab"]))
        var expected = custom
        expected.behavior = nil
        XCTAssertEqual(custom.removing(.multiTap(2)), .update(expected))
    }

    func testAnEmptyStepIsNotLeftAtTheEnd() {
        let rule = CustomRule(input: "f", action: .keystroke(key: "esc"), behavior: dance(["esc", "", "tab"]))
        var expected = rule
        expected.behavior = nil
        XCTAssertEqual(rule.removing(.multiTap(3)), .update(expected))
    }

    func testABehaviorTheRuleDoesNotHaveIsNotPresent() {
        XCTAssertEqual(holdRule(tap: "esc").removing(.multiTap(2)), .notPresent)
        XCTAssertEqual(CustomRule(input: "f", action: .keystroke(key: "esc")).removing(.hold), .notPresent)
        let two = CustomRule(input: "f", action: .keystroke(key: "f"), behavior: dance(["f", "tab"]))
        XCTAssertEqual(two.removing(.multiTap(3)), .notPresent)
        XCTAssertEqual(two.removing(.hold), .notPresent)
    }

    func testPackAndPerKeyboardRulesAreLeftAlone() {
        XCTAssertEqual(holdRule(tap: "esc", pack: "pack").removing(.hold), .managedElsewhere)
        var scoped = holdRule(tap: "esc")
        scoped.deviceOverrides = [DeviceKeyOverride(deviceHash: "a", output: .keystroke(key: "x"))]
        XCTAssertEqual(scoped.removing(.hold), .managedElsewhere)
    }
}
