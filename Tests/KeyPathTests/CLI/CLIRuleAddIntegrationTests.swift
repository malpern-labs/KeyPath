import ArgumentParser
@testable import KeyPathAppKit
@testable import KeyPathCLI
@testable import KeyPathCLISupport
import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CLIRuleAddIntegrationTests: XCTestCase {
    private var facade: RulesFacade!
    private var fixture: CLIStoreFixture!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try CLIStoreFixture()
        facade = RulesFacade(store: fixture.rules, isolatedGate: ConfigurationOperationGate())
    }

    override func tearDown() async throws {
        facade = nil
        try fixture?.remove()
        fixture = nil
        try await super.tearDown()
    }

    func testRuleAddRejectsInvalidJSONValuesBeforeReplacement() async throws {
        _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"))
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let invalidBehaviors = [
            #"{"tapDance":{"windowMs":200,"steps":[]}}"#,
            #"{"tapDance":{"windowMs":65536,"steps":[{"label":"One","action":{"keystroke":{"key":"esc"}}}]}}"#,
            #"{"tapDance":{"windowMs":200,"steps":[{"label":"One","action":{"keystroke":{"key":"notarealkey"}}}]}}"#,
            #"{"macro":{"outputs":[],"source":"keys"}}"#,
            #"{"macro":{"outputs":["notarealkey"],"source":"keys"}}"#,
            #"{"chord":{"keys":["f14","f15"],"output":{"keystroke":{"key":"esc"}},"timeout":150}}"#,
            #"{"dualRole":{"tapAction":{"keystroke":{"key":"a"}},"holdAction":{"keystroke":{"key":"lctl"}},"customTapKeys":["notarealkey"]}}"#,
        ]
        let cases = [["--action", #"{"keystroke":{"key":""}}"#]] + invalidBehaviors.map { ["esc", "--behavior", $0] }
        for flags in [["--dry-run"], []] {
            for args in cases {
                let command = try RuleAdd.parse(["f14"] + args + ["--on-conflict", "replace", "--quiet"] + flags)
                do {
                    try await command.run(facade: facade) { XCTFail("Unexpected apply or hint") }
                    XCTFail("Invalid JSON value replaced a rule: \(args)")
                } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 3) }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testRuleAddRejectsShiftedOutputWhenItWouldBeDiscarded() throws {
        for flags in [["--dry-run"], []] {
            for args in [["f14", "--tap", "esc", "--hold", "lctl"],
                         ["f14", "--behavior", #"{"tapOrTapDance":{"_0":{"tap":{}}}}"#]]
            {
                XCTAssertThrowsError(try RuleAdd.parse(args + ["--shifted", "tab"] + flags))
            }
            XCTAssertNoThrow(try RuleAdd.parse(["f14", "esc", "--shifted", "tab"] + flags))
        }
    }

    func testRuleAddPreviewRefusesTheSameLayerConflictAsWrite() async throws {
        _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"))
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        for flags in [["--dry-run"], []] {
            let command = try RuleAdd.parse(["f14", "b", "--layer", "nav", "--on-conflict", "replace", "--quiet"] + flags)
            do {
                try await command.run(facade: facade) { XCTFail("Unexpected apply or hint") }
                XCTFail("Cross-layer replacement should conflict")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testRuleAddPreviewDoesNotWriteAnAcceptedReplacement() async throws {
        _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"))
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let command = try RuleAdd.parse(["f14", "b", "--on-conflict", "replace", "--quiet", "--dry-run"])
        try await command.run(facade: facade) { XCTFail("Unexpected apply or hint") }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testRuleEnsureRetriesExplicitApplyWithoutRewriting() throws {
        for args in [["f14", "a"], ["--from-file", "rules.json"]] {
            XCTAssertTrue(try RuleEnsure.parse(args + ["--apply"]).shouldApplyOrHint(changed: false))
            XCTAssertFalse(try RuleEnsure.parse(args).shouldApplyOrHint(changed: false))
            XCTAssertFalse(try RuleEnsure.parse(args + ["--apply", "--dry-run"]).shouldApplyOrHint(changed: true))
        }
    }

    func testUnchangedEnsureRetriesReloadAndPropagatesFailure() async throws {
        actor Reload {
            var attempts = 0
            func fail() throws {
                attempts += 1
                throw CLIExitCode.serviceUnreachable.exitCode
            }
        }
        let reload = Reload()
        let store = fixture.rules
        _ = try await facade.addSimpleRemap(input: "f14", output: "a")
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        let batch = fixture.directory.appendingPathComponent("rules.json")
        try Data(#"[{"input":"f14","output":"a"}]"#.utf8).write(to: batch)
        for args in [["f14", "a"], ["--from-file", batch.path]] {
            let command = try RuleEnsure.parse(args + ["--apply", "--quiet"])
            do {
                try await command.run(facade: facade) { try await reload.fail() }
                XCTFail("A failed reload must reach the caller")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 6) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        let count = await reload.attempts
        XCTAssertEqual(count, 2)
    }

    // MARK: - KeyAction JSON decoding (all 13 variants)

    func testDecodeKeystrokeAction() throws {
        let json = #"{"keystroke":{"key":"esc"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .keystroke(key: "esc"))
    }

    func testDecodeHyperAction() throws {
        let json = #"{"hyper":{}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .hyper)
    }

    func testDecodeMehAction() throws {
        let json = #"{"meh":{}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .meh)
    }

    func testDecodeLaunchAppAction() throws {
        let json = #"{"launchApp":{"name":"Safari","bundleId":"com.apple.Safari"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .launchApp(name: "Safari", bundleId: "com.apple.Safari"))
    }

    func testDecodeOpenURLAction() throws {
        let json = #"{"openURL":{"_0":"https://example.com"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .openURL("https://example.com"))
    }

    func testDecodeOpenFolderAction() throws {
        let json = #"{"openFolder":{"path":"~/Documents","name":"Docs"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .openFolder(path: "~/Documents", name: "Docs"))
    }

    func testDecodeRunScriptAction() throws {
        let json = #"{"runScript":{"path":"~/.scripts/foo.sh","name":"Foo"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .runScript(path: "~/.scripts/foo.sh", name: "Foo"))
    }

    func testDecodeSystemActionAction() throws {
        let json = #"{"systemAction":{"id":"volume-up"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .systemAction(id: "volume-up"))
    }

    func testDecodeNotifyAction() throws {
        let json = #"{"notify":{"title":"Done","body":"Build succeeded","sound":true}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .notify(title: "Done", body: "Build succeeded", sound: true))
    }

    func testDecodeWindowActionAction() throws {
        let json = #"{"windowAction":{"position":"left-half"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .windowAction(position: "left-half"))
    }

    func testDecodeFakeKeyAction() throws {
        let json = #"{"fakeKey":{"name":"vk1","action":"tap"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .fakeKey(name: "vk1", action: .tap))
    }

    func testDecodeActivateLayerAction() throws {
        let json = #"{"activateLayer":{"name":"nav"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .activateLayer(name: "nav"))
    }

    func testDecodeRawKanataAction() throws {
        let json = #"{"rawKanata":{"_0":"(multi lctl c)"}}"#
        let action = try decode(KeyAction.self, from: json)
        XCTAssertEqual(action, .rawKanata("(multi lctl c)"))
    }

    // MARK: - MappingBehavior JSON decoding

    func testDecodeDualRoleBehavior() throws {
        let json = #"{"dualRole":{"tapAction":{"keystroke":{"key":"a"}},"holdAction":{"keystroke":{"key":"lctl"}},"tapTimeout":200,"holdTimeout":200,"activateHoldOnOtherKey":true}}"#
        let behavior = try decode(MappingBehavior.self, from: json)
        if case let .dualRole(d) = behavior {
            XCTAssertEqual(d.tapAction, .keystroke(key: "a"))
            XCTAssertEqual(d.holdAction, .keystroke(key: "lctl"))
            XCTAssertEqual(d.tapTimeout, 200)
            XCTAssertTrue(d.activateHoldOnOtherKey)
        } else {
            XCTFail("Expected dualRole")
        }
    }

    func testDecodeMacroBehavior() throws {
        let json = #"{"macro":{"text":"hello world","outputs":[],"source":"text"}}"#
        let behavior = try decode(MappingBehavior.self, from: json)
        if case let .macro(m) = behavior {
            XCTAssertEqual(m.text, "hello world")
            XCTAssertEqual(m.source, .text)
        } else {
            XCTFail("Expected macro")
        }
    }

    func testDecodeChordBehavior() throws {
        let json = #"{"chord":{"keys":["j","k"],"output":{"keystroke":{"key":"esc"}},"timeout":200}}"#
        let behavior = try decode(MappingBehavior.self, from: json)
        if case let .chord(c) = behavior {
            XCTAssertEqual(c.keys, ["j", "k"])
            XCTAssertEqual(c.output, .keystroke(key: "esc"))
            XCTAssertEqual(c.timeout, 200)
        } else {
            XCTFail("Expected chord")
        }
    }

    func testDecodeTapDanceBehavior() throws {
        let json = #"{"tapOrTapDance":{"tapDance":{"_0":{"windowMs":200,"steps":[{"label":"Single","action":{"keystroke":{"key":"esc"}}},{"label":"Double","action":{"keystroke":{"key":"caps"}}}]}}}}"#
        let behavior = try decode(MappingBehavior.self, from: json)
        if case let .tapOrTapDance(.tapDance(td)) = behavior {
            XCTAssertEqual(td.windowMs, 200)
            XCTAssertEqual(td.steps.count, 2)
            XCTAssertEqual(td.steps[0].action, .keystroke(key: "esc"))
        } else {
            XCTFail("Expected tapDance, got \(behavior)")
        }
    }

    // MARK: - Invalid JSON

    func testDecodeInvalidActionJSONThrows() {
        let json = #"{"bogus": "nope"}"#
        XCTAssertThrowsError(try decode(KeyAction.self, from: json))
    }

    func testDecodeInvalidBehaviorJSONThrows() {
        let json = #"{"notReal": {}}"#
        XCTAssertThrowsError(try decode(MappingBehavior.self, from: json))
    }

    func testDecodeMalformedJSONThrows() {
        let json = "not json at all"
        XCTAssertThrowsError(try decode(KeyAction.self, from: json))
    }

    // MARK: - End-to-end add with action JSON via facade

    func testAddRuleWithHyperAction() async throws {
        let result = try await facade.addRule(input: "caps", action: .hyper)
        guard case let .created(detail) = result else {
            XCTFail("Expected .created")
            return
        }
        XCTAssertEqual(detail.action, .hyper)

        let shown = await facade.showRule(input: "caps")
        XCTAssertEqual(shown?.action, .hyper)
    }

    func testAddRuleWithLaunchAppAction() async throws {
        let result = try await facade.addRule(
            input: "f13",
            action: .launchApp(name: "Safari", bundleId: "com.apple.Safari")
        )
        guard case let .created(detail) = result else {
            XCTFail("Expected .created")
            return
        }
        XCTAssertEqual(detail.action, .launchApp(name: "Safari", bundleId: "com.apple.Safari"))
    }

    func testAddRuleWithMacroBehavior() async throws {
        let behavior = MappingBehavior.macro(MacroBehavior(text: "hello", source: .text))
        let result = try await facade.addRule(
            input: "f14",
            action: .keystroke(key: "f14"),
            behavior: behavior
        )
        guard case let .created(detail) = result else {
            XCTFail("Expected .created")
            return
        }
        if case let .macro(m) = detail.behavior {
            XCTAssertEqual(m.text, "hello")
        } else {
            XCTFail("Expected macro behavior")
        }
    }

    func testSingleKeyChordAndShiftedMergeRefusedBeforeWriting() async throws {
        let tap = KeyAction.keystroke(key: "a")
        let role = DualRoleBehavior(tapAction: tap, holdAction: .keystroke(key: "lctl"))
        _ = try await facade.addRule(input: "f14", action: tap, behavior: .dualRole(role))
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let chord = ChordBehavior(keys: ["j", "k"], output: .keystroke(key: "esc"), timeout: 150)
        for preview in [true, false] {
            do {
                _ = try await facade.addRule(input: "j", action: .keystroke(key: "j"), behavior: .chord(chord), dryRun: preview)
                XCTFail("Single-key chord would generate an undefined alias")
            } catch KeyPathError.configuration(.validationFailed) {}
            XCTAssertEqual(try Data(contentsOf: file), before)
            do {
                _ = try await facade.addRule(input: "f14", action: .keystroke(key: "esc"), shiftedOutput: "tab", onConflict: .merge, dryRun: preview)
                XCTFail("Merge would drop the supplied shifted output")
            } catch KeyPathError.configuration(.validationFailed) {}
            let flags = preview ? ["--dry-run"] : []
            let command = try RuleAdd.parse(["f14", "esc", "--shifted", "tab", "--on-conflict", "merge", "--quiet"] + flags)
            do {
                try await command.run(facade: facade) { XCTFail("Unexpected apply or hint") }
                XCTFail("CLI merge would drop the supplied shifted output")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 3) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    // MARK: - CLIRuleDetail serialization round-trip

    func testRuleDetailEncodesAndDecodes() async throws {
        _ = try await facade.addRule(
            input: "caps",
            action: .hyper,
            title: "Hyper Key",
            notes: "Makes caps into hyper",
            targetLayer: "base"
        )
        let detail = await facade.showRule(input: "caps")!

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(detail)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(CLIRuleDetail.self, from: data)

        XCTAssertEqual(decoded.input, "caps")
        XCTAssertEqual(decoded.action, .hyper)
        XCTAssertNil(decoded.shiftedOutput)
        XCTAssertEqual(decoded.title, "Hyper Key")
        XCTAssertEqual(decoded.targetLayer, "base")
    }

    // MARK: - RuleAddResult serialization

    func testRuleAddResultCreatedEncodesCorrectly() throws {
        let detail = CLIRuleDetail(
            input: "caps", action: .hyper, behavior: nil,
            shiftedOutput: nil, title: nil, notes: nil,
            targetLayer: "base", deviceOverrides: nil,
            isEnabled: true, createdAt: Date()
        )
        let result = RuleAddResult.created(detail)
        let encoder = JSONEncoder()
        let data = try encoder.encode(result)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains("\"status\":\"created\""))
    }

    func testRuleAddResultSkippedEncodesCorrectly() throws {
        let result = RuleAddResult.skipped
        let encoder = JSONEncoder()
        let data = try encoder.encode(result)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains("\"status\":\"skipped\""))
    }

    // MARK: - Helpers

    private func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        let data = json.data(using: .utf8)!
        return try JSONDecoder().decode(type, from: data)
    }
}
