import ArgumentParser
import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCLI
@testable import KeyPathRulesCore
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
            let ensured = try await makeStore(rules)
            let outcome = try await RulesFacade(store: ensured).ensureRules([RulesFacade.remapRule(input: "ralt", output: "f18")])
            XCTAssertEqual(outcome, [.unchanged])
            let kept = try await ensured.loadForMutation()
            XCTAssertEqual(kept.map(\.title), rules.map(\.title))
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
        for (saved, shown) in [("ret", "enter"), ("spc", "space"), ("bspc", "backspace"), ("ralt", "rightalt"), ("eql", "equal"), ("grv", "grave"),
                               ("`", "grave"), ("-", "minus"), ("=", "equal")]
        {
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
        let title = try await RulesFacade(store: store).enableRule(input: "a")?.title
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

    /// Another program can save the file while a command is checking its change.
    func testACommandDoesNotSaveOverRulesThatChangedWhileItWasChecking() async throws {
        let edits: [(String, @Sendable (RulesFacade) async throws -> Void)] = [
            ("ensure", { try await $0.addSimpleRemap(input: "f14", output: "z") }),
            ("add", { _ = try await $0.addRule(input: "f14", action: .keystroke(key: "z")) }),
            ("enable", { _ = try await $0.enableRule(input: "f13") })
        ]
        for (name, edit) in edits {
            let store = try await makeStore([CustomRule(input: "f13", action: .keystroke(key: "x"), isEnabled: false)])
            let other = [CustomRule(input: "f15", action: .keystroke(key: "y"))]
            let facade = RulesFacade(store: store, collectionLoader: {
                try? await store.saveRules(other)
                return []
            })
            do {
                try await edit(facade)
                XCTFail("\(name) saved over another program's change")
            } catch is RulesChangedDuringEditError {}
            let saved = try await store.loadForMutation()
            XCTAssertEqual(saved.map(\.input), ["f15"], name)
        }
    }

    func testAChangedFileIsReportedAsAConflict() throws {
        let command = try RuleRemove.parse(["f13", "--quiet"])
        for source in [command, nil] as [RuleRemove?] {
            let reported = KeyPathCLI.reported(RulesChangedDuringEditError(), from: source)
            XCTAssertEqual((reported as? ExitCode)?.rawValue, 4)
        }
        XCTAssertTrue(KeyPathCLI.reported(CancellationError(), from: command) is CancellationError)
        // The shortcuts must find their options too, or --json gets plain text.
        XCTAssertEqual(try KeyPathCLI.globalOptions(of: UnmapShortcut.parse(["f13", "--json"]))?.json, true)
        XCTAssertEqual(try KeyPathCLI.globalOptions(of: RemapShortcut.parse(["f13", "a", "--json"]))?.json, true)
    }

    /// Ensure, add and remove act on one layer, so the same key keeps its rules on the others.
    func testCommandsLeaveOtherLayersAlone() async throws {
        let base = CustomRule(title: "Base", input: "f13", action: .keystroke(key: "y"))
        let onNav = CustomRule(title: "Nav", input: "f13", action: .keystroke(key: "x"), targetLayer: .navigation)
        let edits: [(String, @Sendable (RulesFacade) async throws -> Void)] = [
            ("ensure", { _ = try await $0.addSimpleRemap(input: "f13", output: "z") }),
            ("ensure tap-hold", { _ = try await $0.ensureRules([RulesFacade.remapRule(input: "f13", output: "z", hold: "lctl")]) }),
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

    // MARK: - Naming a layer

    private func perLayerRules(on: Bool) -> [CustomRule] {
        [("Base", RuleCollectionLayer.base, "a"), ("Nav", .navigation, "b"), ("Work", .custom("work"), "c")].map {
            CustomRule(title: $0.0, input: "f13", action: .keystroke(key: $0.2), isEnabled: on, targetLayer: $0.1)
        }
    }

    /// Each command, given a layer, changes that layer's rule and no other.
    func testCommandsActOnTheLayerNamed() async throws {
        for (name, title) in [("base", "Base"), ("nav", "Nav"), ("Navigation", "Nav"), ("WORK", "Work")] {
            let others = ["Base", "Nav", "Work"].filter { $0 != title }
            let on = try await makeStore(perLayerRules(on: true))
            let shown = await RulesFacade(store: on).showRule(input: "f13", layer: name)
            XCTAssertEqual(shown?.title, title)
            let disabled = try await RulesFacade(store: on).disableRule(input: "f13", layer: name)
            XCTAssertEqual(disabled?.title, title)
            let stillOn = try await on.loadForMutation().filter(\.isEnabled).map(\.title)
            XCTAssertEqual(stillOn, others, "disable --layer \(name)")

            let off = try await makeStore(perLayerRules(on: false))
            let enabled = try await RulesFacade(store: off).enableRule(input: "f13", layer: name)
            XCTAssertEqual(enabled?.layer, shown?.targetLayer)
            let nowOn = try await off.loadForMutation().filter(\.isEnabled).map(\.title)
            XCTAssertEqual(nowOn, [title], "enable --layer \(name)")

            let removed = try await RulesFacade(store: off).removeRemap(input: "f13", layer: name)
            XCTAssertEqual(removed?.title, title)
            let left = try await off.loadForMutation().map(\.title)
            XCTAssertEqual(left, others, "remove --layer \(name)")
        }
    }

    /// A layer without a rule for the key must not fall back to another layer's rule.
    func testALayerWithoutTheRuleChangesNothing() async throws {
        let store = try await makeStore(perLayerRules(on: true))
        let before = try await store.loadForMutation()
        let facade = RulesFacade(store: store)
        let shown = await facade.showRule(input: "f13", layer: "media")
        let disabled = try await facade.disableRule(input: "f13", layer: "media")
        let enabled = try await facade.enableRule(input: "f13", layer: "media")
        let removed = try await facade.removeRemap(input: "f13", layer: "media")
        XCTAssertNil(shown)
        XCTAssertNil(disabled)
        XCTAssertNil(enabled)
        XCTAssertNil(removed)
        let after = try await store.loadForMutation()
        XCTAssertEqual(after, before)
        let layers = await facade.layers(withRuleFor: "f13")
        XCTAssertEqual(layers, ["base", "nav", "work"])
        let error = missingRule("f13", layer: "media", otherLayers: layers)
        XCTAssertEqual(error.message, "Rule not found: 'f13' on layer 'media'")
        XCTAssertEqual(error.hint, "This key has a rule on: base, nav, work")
    }

    func testTheShowCommandReadsTheLayerOption() async throws {
        let store = try await makeStore([nav])
        try await RuleShow.parse(["ralt", "--layer", "nav", "--quiet"]).run(store: store)
        do {
            try await RuleShow.parse(["ralt", "--layer", "base", "--quiet"]).run(store: store)
            XCTFail("showed the navigation rule for base")
        } catch let code as ExitCode { XCTAssertEqual(code, CLIExitCode.notFound.exitCode) }
    }

    func testUnmapTakesALayer() throws {
        XCTAssertEqual(try UnmapShortcut.parse(["f13", "--layer", "nav"]).rule.layer, "nav")
    }

    /// Kanata refuses a configuration that lists one key twice.
    func testTwoCollectionsUsingOneKeyUnderTwoNamesConflict() {
        for (one, other) in [("-", "minus"), ("=", "eql"), ("`", "grave"), ("ret", "enter")] {
            let collections = [one, other].map {
                RuleCollection(name: $0, summary: "", category: .custom, mappings: [KeyMapping(input: $0, action: .keystroke(key: "b"))])
            }
            XCTAssertEqual(AdmissionEngine.conflicts(in: collections).count, 1, "\(one) and \(other)")
        }
    }

    func testARecordedSymbolNamesItsPhysicalKey() {
        for (name, code) in [("`", 50), ("-", 27), ("=", 24), (";", 41), ("[", 33)] as [(String, UInt16)] {
            XCTAssertEqual(KanataKeyCodeMap.keyCode(for: name), code, name)
        }
    }
}
