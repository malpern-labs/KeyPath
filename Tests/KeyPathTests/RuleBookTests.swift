import Foundation
@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class RuleBookTests: XCTestCase {
    func testTheShownRuleIsAlsoTheOneEditedAndReset() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let nav = CustomRule(title: "Nav", input: "ralt", action: .keystroke(key: "f17"), targetLayer: .navigation)
        let alias = CustomRule(title: "Alias", input: "rightalt", action: .keystroke(key: "f18"))
        let exact = CustomRule(title: "Exact", input: "ralt", action: .keystroke(key: "f19"), isEnabled: false, notes: "Retain")
        let rules = [nav, alias, exact]
        manager.customRules = rules
        try await manager.customRulesStore.saveRules(rules)
        let cli = await manager.customRulesStore.showRule(input: "RALT")
        XCTAssertEqual(cli?.title, exact.title)
        XCTAssertEqual(cli?.isEnabled, false)
        XCTAssertEqual(manager.getCustomRule(forInput: "RALT")?.id, exact.id)
        let edit = manager.makeCustomRule(input: "RALT", output: "f20", layer: .base)
        XCTAssertEqual(edit.id, exact.id)
        XCTAssertEqual(edit.notes, exact.notes)
        XCTAssertEqual(LiveKeyboardOverlayController.resettableRule(input: "RALT", layer: "base", in: rules)?.id, exact.id)
        XCTAssertEqual(manager.getCustomRule(forInput: "rightalt", layer: .navigation)?.id, nav.id)
        XCTAssertNil(RuleCollectionsManager.assignmentRule(input: "ralt", layer: .base, in: rules))
    }

    func testPackContributionNeverBecomesTheEditableRule() throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let pack = CustomRule(input: "caps", action: .keystroke(key: "x"), packSource: "test")
        let own = CustomRule(input: "capslock", action: .keystroke(key: "y"))
        manager.customRules = [pack, own]
        XCTAssertEqual(manager.getCustomRule(forInput: "caps", layer: .base)?.id, own.id)
        XCTAssertEqual(manager.makeCustomRule(input: "caps", output: "z", layer: .base).id, own.id)
        manager.customRules = [pack]
        XCTAssertNotEqual(manager.makeCustomRule(input: "caps", output: "z", layer: .base).id, pack.id)
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(input: "caps", layer: "base", in: [pack]))
    }

    func testLayerNamesAndSpelledOutKeysUsePersistedIdentity() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let own = CustomRule(input: "right option", action: .keystroke(key: "x"), targetLayer: .custom("Work"))
        try await manager.customRulesStore.saveRules([own])
        manager.customRules = try await manager.customRulesStore.loadForMutation()
        XCTAssertEqual(manager.getCustomRule(forInput: "ralt", layer: .custom("Work"))?.id, own.id)
        XCTAssertEqual(manager.makeCustomRule(input: "ralt", output: "y", layer: .custom("Work")).id, own.id)
        XCTAssertNil(manager.getCustomRule(forInput: "ralt", layer: .base))
        let cli = await manager.customRulesStore.showRule(input: "ralt")
        XCTAssertEqual(cli?.targetLayer, "work")
    }

    func testSelectionDoesNotHideOtherOwnersOrPromoteAPack() {
        let alias = CustomRule(input: "rightalt", action: .keystroke(key: "x"))
        let direct = CustomRule(input: "ralt", action: .keystroke(key: "y"), isEnabled: false)
        let pack = CustomRule(input: "ralt", action: .keystroke(key: "z"), packSource: "test")
        let nav = CustomRule(input: "ralt", action: .keystroke(key: "a"), targetLayer: .navigation)
        for rules in [[nav, pack, direct, alias], [alias, pack, nav, direct], [direct, pack, alias, nav]] {
            let selection = RuleBook(rules).resolve("ralt")
            XCTAssertEqual(selection.selected?.rule, direct)
            XCTAssertEqual(selection.editable?.rule, direct)
            XCTAssertEqual(selection.matches.map(\.rule), rules)
            XCTAssertEqual(RuleBook(rules).resolve("rightalt", layer: .base).editable?.rule, alias)
        }
        let owned = RuleBook([nav, pack]).resolve("ralt")
        XCTAssertEqual(owned.selected?.rule, pack)
        XCTAssertNil(owned.editable)
    }

    func testSimultaneousInputsUseAdmissionIdentity() {
        let pair = CustomRule(input: "s rightalt", action: .keystroke(key: "x"))
        let single = CustomRule(input: "s", action: .keystroke(key: "y"))
        let book = RuleBook([pair, single])
        XCTAssertEqual(book.resolve("ralt s").editable?.rule, pair)
        XCTAssertEqual(book.resolve("s").matches.map(\.rule), [single])
        XCTAssertEqual(book.resolve("s s").matches.count, 0)
        XCTAssertEqual(LiveKeyboardOverlayController.resettableInputs(in: [
            CustomRule(input: "right option", action: .keystroke(key: "f18"))
        ], layer: "base"), ["ralt"])
    }
}
