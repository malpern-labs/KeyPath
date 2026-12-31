import Foundation
@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

/// The app and the command line must pick the same saved rule for a key.
@MainActor
final class RuleBookTests: XCTestCase {
    private func makeStore(_ rules: [CustomRule]) async throws -> CustomRulesStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rule-book-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
        try await store.saveRules(rules)
        return store
    }

    private let nav = CustomRule(title: "Nav", input: "ralt", action: .keystroke(key: "f17"), targetLayer: .navigation)
    private let alias = CustomRule(title: "Alias", input: "rightalt", action: .keystroke(key: "f18"), isEnabled: false)
    private let exact = CustomRule(title: "Exact", input: "ralt", action: .keystroke(key: "f19"), notes: "Keep")

    func testTheMapperSavesOverTheRuleItShows() throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        manager.customRules = [nav, alias, exact]
        XCTAssertEqual(manager.getCustomRule(forInput: "ralt", layer: .base)?.id, exact.id)
        XCTAssertEqual(manager.makeCustomRule(input: "ralt", output: "f20", layer: .base).id, exact.id)
    }

    func testResetRemovesTheRuleTheMapperShows() {
        let rule = LiveKeyboardOverlayController.resettableRule(input: "ralt", layer: "base", in: [nav, alias, exact])
        XCTAssertEqual(rule?.id, exact.id)
    }

    /// The working rule comes before one that is off, even if that one has the name asked for.
    func testARuleThatIsOnComesBeforeOneThatIsOff() async throws {
        let live = CustomRule(title: "Live", input: "rightalt", action: .keystroke(key: "f18"), notes: "Keep")
        let off = CustomRule(title: "Off", input: "ralt", action: .keystroke(key: "f19"), isEnabled: false)
        for rules in [[live, off], [off, live]] {
            XCTAssertEqual(RuleBook(rules).rule(for: "ralt")?.id, live.id)
            let store = try await makeStore(rules)
            _ = try await RulesFacade(store: store).disableRule(input: "ralt")
            let on = try await store.loadForMutation().filter(\.isEnabled)
            XCTAssertEqual(on, [], "disable left the working rule on")
            let found = try await RulesFacade(store: makeStore(rules)).requireGeneratable(inOrder: [RulesFacade.remapRule(input: "ralt", output: "f18")])
            XCTAssertEqual(found.first??.title, "Live")
        }
        var named = live
        named.isEnabled = false
        XCTAssertEqual(RuleBook([named, off]).rule(for: "ralt")?.id, off.id, "with both off, the name decides")
    }

    func testTheMapperKeepsTheShownRuleUnderAKeysOtherNames() throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        for (shown, saved) in [("backspace", "bspc"), ("enter", "ret"), ("space", "spc")] {
            let live = CustomRule(input: shown, action: .keystroke(key: "b"))
            let off = CustomRule(input: saved, action: .keystroke(key: "a"), isEnabled: false)
            for rules in [[live, off], [off, live]] {
                manager.customRules = rules
                XCTAssertEqual(manager.getCustomRule(forInput: shown, layer: .base)?.id, live.id)
                XCTAssertEqual(manager.makeCustomRule(input: saved, output: "c", layer: .base).id, live.id)
            }
        }
    }

    func testResetIsOfferedForAKeySavedUnderItsOtherName() {
        for (saved, shown) in [("ret", "enter"), ("spc", "space"), ("bspc", "backspace"), ("ralt", "rightalt"), ("eql", "equal"), ("grv", "grave")] {
            let rules = [CustomRule(input: saved, action: .keystroke(key: "f18"))]
            XCTAssertTrue(LiveKeyboardOverlayController.resettableInputs(in: rules, layer: "base").contains(shown), saved)
        }
    }

    /// Reset must work wherever it is offered.
    func testANameWithASpaceIsStillOneKey() {
        for (saved, shown) in [("caps lock", "capslock"), ("left shift", "leftshift"), ("right option", "rightalt")] {
            let rules = [CustomRule(input: saved, action: .keystroke(key: "f18"))]
            XCTAssertTrue(LiveKeyboardOverlayController.resettableInputs(in: rules, layer: "base").contains(shown), saved)
            XCTAssertNotNil(LiveKeyboardOverlayController.resettableRule(input: shown, layer: "base", in: rules), saved)
        }
        let pair = [CustomRule(input: "s d", action: .keystroke(key: "f18"))]
        XCTAssertEqual(LiveKeyboardOverlayController.resettableInputs(in: pair, layer: "base"), [])
        for key in ["s", "d", "sd"] {
            XCTAssertNil(RuleBook(pair).rule(for: key))
        }
    }

    func testEnablingAKeyThatAlreadyWorksChangesNothing() async throws {
        let rules = [CustomRule(title: "Off", input: "a", action: .keystroke(key: "b"), isEnabled: false),
                     CustomRule(title: "On", input: "a", action: .keystroke(key: "c"))]
        let store = try await makeStore(rules)
        let before = try await store.loadForMutation()
        let title = try await RulesFacade(store: store).enableRule(input: "a")
        let after = try await store.loadForMutation()
        XCTAssertEqual(title, "On")
        XCTAssertEqual(after, before)
    }

    func testTheCommandLineShowsTheRuleTheAppShows() async throws {
        let store = try await makeStore([nav, alias, exact])
        let shown = await RulesFacade(store: store).showRule(input: "ralt")
        XCTAssertEqual(shown?.title, "Exact")
    }

    func testEnableTurnsOnTheRuleThatShowPrints() async throws {
        let store = try await makeStore([CustomRule(title: "Nav", input: "f13", action: .keystroke(key: "x"), isEnabled: false, targetLayer: .navigation),
                                         CustomRule(title: "Base", input: "f13", action: .keystroke(key: "y"), isEnabled: false)])
        _ = try await RulesFacade(store: store).enableRule(input: "f13")
        let enabled = try await store.loadForMutation().filter(\.isEnabled).map(\.title)
        XCTAssertEqual(enabled, ["Base"])
    }

    func testDisableTurnsOffTheRuleThatShowPrints() async throws {
        let store = try await makeStore([CustomRule(title: "Nav", input: "f13", action: .keystroke(key: "x"), targetLayer: .navigation),
                                         CustomRule(title: "Base", input: "f13", action: .keystroke(key: "y"))])
        _ = try await RulesFacade(store: store).disableRule(input: "f13")
        let enabled = try await store.loadForMutation().filter(\.isEnabled).map(\.title)
        XCTAssertEqual(enabled, ["Nav"])
    }

    /// Ensure, add and remove act on one layer, so the same key keeps its rules on the others.
    func testCommandsLeaveOtherLayersAlone() async throws {
        let base = CustomRule(title: "Base", input: "f13", action: .keystroke(key: "y"))
        let onNav = CustomRule(title: "Nav", input: "f13", action: .keystroke(key: "x"), targetLayer: .navigation)
        let edits: [(String, @Sendable (RulesFacade) async throws -> Void)] = [
            ("ensure", { _ = try await $0.addSimpleRemap(input: "f13", output: "z") }),
            ("ensure tap-hold", { _ = try await $0.addTapHoldRemap(input: "f13", tap: "z", hold: "lctl") }),
            ("add replace", { _ = try await $0.addRule(input: "f13", action: .keystroke(key: "z"), onConflict: .replace) }),
            ("remove", { _ = try await $0.removeRemap(input: "f13") })
        ]
        for (name, edit) in edits {
            let store = try await makeStore([base, onNav])
            try await edit(RulesFacade(store: store))
            let kept = try await store.loadForMutation().contains { $0.id == onNav.id }
            XCTAssertTrue(kept, "\(name) deleted the navigation rule")
        }
    }

    func testAddOnOneLayerDoesNotConflictWithAnother() async throws {
        let store = try await makeStore([CustomRule(title: "Base", input: "h", action: .keystroke(key: "y"))])
        do {
            _ = try await RulesFacade(store: store).addRule(input: "h", action: .keystroke(key: "left"), targetLayer: "nav")
        } catch { XCTFail("refused: \(error)") }
        let count = try await store.loadForMutation().count
        XCTAssertEqual(count, 2)
    }
}
