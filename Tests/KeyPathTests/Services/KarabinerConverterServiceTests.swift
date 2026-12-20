@testable import KeyPathAppKit
@testable import KeyPathRulesCore
import XCTest

// MARK: - Key Translator Tests

final class KarabinerKeyTranslatorTests: XCTestCase {
    func testBasicKeyTranslation() {
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("a"), "a")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("z"), "z")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("1"), "1")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("0"), "0")
    }

    func testSpecialKeyTranslation() {
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("return_or_enter"), "ret")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("escape"), "esc")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("delete_or_backspace"), "bspc")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("spacebar"), "spc")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("tab"), "tab")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("caps_lock"), "caps")
    }

    func testArrowKeys() {
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("up_arrow"), "up")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("down_arrow"), "down")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("left_arrow"), "left")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("right_arrow"), "right")
    }

    func testModifierTranslation() {
        XCTAssertEqual(KarabinerKeyTranslator.modifierToKanata("left_command"), "lmet")
        XCTAssertEqual(KarabinerKeyTranslator.modifierToKanata("left_shift"), "lsft")
        XCTAssertEqual(KarabinerKeyTranslator.modifierToKanata("left_control"), "lctl")
        XCTAssertEqual(KarabinerKeyTranslator.modifierToKanata("left_option"), "lalt")
        XCTAssertEqual(KarabinerKeyTranslator.modifierToKanata("command"), "lmet")
    }

    func testSymbolKeys() {
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("grave_accent_and_tilde"), "grv")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("semicolon"), "scln")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("quote"), "apo")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("open_bracket"), "lbrc")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("close_bracket"), "rbrc")
    }

    func testConsumerKeyTranslation() {
        XCTAssertEqual(KarabinerKeyTranslator.consumerKeyToKanata("volume_increment"), "volu")
        XCTAssertEqual(KarabinerKeyTranslator.consumerKeyToKanata("volume_decrement"), "vold")
        XCTAssertEqual(KarabinerKeyTranslator.consumerKeyToKanata("mute"), "mute")
        XCTAssertEqual(KarabinerKeyTranslator.consumerKeyToKanata("play_or_pause"), "pp")
    }

    func testUnknownKeyReturnsNil() {
        XCTAssertNil(KarabinerKeyTranslator.toKanata("nonexistent_key"))
        XCTAssertNil(KarabinerKeyTranslator.consumerKeyToKanata("nonexistent_consumer_key"))
        XCTAssertNil(KarabinerKeyTranslator.modifierToKanata("nonexistent_modifier"))
    }

    func testKanataExpressionWithModifiers() {
        XCTAssertEqual(
            KarabinerKeyTranslator.toKanataExpression(keyCode: "a", modifiers: ["left_command"]),
            "M-a"
        )
        XCTAssertEqual(
            KarabinerKeyTranslator.toKanataExpression(keyCode: "c", modifiers: ["left_command", "left_shift"]),
            "M-S-c"
        )
        XCTAssertEqual(
            KarabinerKeyTranslator.toKanataExpression(keyCode: "a", modifiers: []),
            "a"
        )
    }

    func testKanataExpressionWithUnknownKey() {
        XCTAssertNil(KarabinerKeyTranslator.toKanataExpression(keyCode: "nonexistent"))
    }

    func testFunctionKeys() {
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("f1"), "f1")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("f12"), "f12")
        XCTAssertEqual(KarabinerKeyTranslator.toKanata("f20"), "f20")
    }
}

// MARK: - Converter Service Tests

final class KarabinerConverterServiceTests: XCTestCase {
    let service = KarabinerConverterService()

    // MARK: - JSON Parsing

    func testEmptyJSONThrows() {
        let data = "{}".data(using: .utf8)!
        do {
            _ = try service.convert(data: data, profileIndex: nil)
            XCTFail("Should throw for missing profiles")
        } catch let error as KarabinerImportError {
            if case .invalidJSON = error {
                // Expected - profiles key missing
            } else if case .noProfiles = error {
                // Also acceptable
            } else {
                XCTFail("Unexpected error type: \(error)")
            }
        } catch {
            // Acceptable - decoding error
        }
    }

    func testEmptyProfilesThrows() throws {
        let json = """
        { "profiles": [] }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        do {
            _ = try service.convert(data: data, profileIndex: nil)
            XCTFail("Should throw for empty profiles")
        } catch let error as KarabinerImportError {
            if case .noProfiles = error {} else {
                XCTFail("Expected noProfiles, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testProfileIndexOutOfRange() throws {
        let json = """
        { "profiles": [{ "name": "Default", "simple_modifications": [] }] }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        do {
            _ = try service.convert(data: data, profileIndex: 5)
            XCTFail("Should throw for out-of-range index")
        } catch let error as KarabinerImportError {
            if case .profileIndexOutOfRange = error {} else {
                XCTFail("Expected profileIndexOutOfRange, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testGetProfiles() throws {
        let json = """
        {
            "profiles": [
                { "name": "Default", "selected": true },
                { "name": "Gaming", "selected": false }
            ]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let profiles = try service.getProfiles(from: data)
        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles[0].name, "Default")
        XCTAssertTrue(profiles[0].isSelected)
        XCTAssertEqual(profiles[1].name, "Gaming")
        XCTAssertFalse(profiles[1].isSelected)
    }

    // MARK: - Simple Modifications

    func testSimpleModificationConversion() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "simple_modifications": [
                    {
                        "from": { "key_code": "caps_lock" },
                        "to": [{ "key_code": "escape" }]
                    }
                ]
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections[0].name, "Karabiner Simple Remaps")
        XCTAssertEqual(result.collections[0].mappings.count, 1)
        XCTAssertEqual(result.collections[0].mappings[0].input, "caps")
        XCTAssertEqual(result.collections[0].mappings[0].action.outputString, "esc")
    }

    func testMultipleSimpleModifications() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "simple_modifications": [
                    {
                        "from": { "key_code": "caps_lock" },
                        "to": [{ "key_code": "escape" }]
                    },
                    {
                        "from": { "key_code": "escape" },
                        "to": [{ "key_code": "caps_lock" }]
                    }
                ]
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections[0].mappings.count, 2)
    }

    // MARK: - Complex Modifications - Simple Remap

    func testComplexSimpleRemap() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Vim arrows",
                        "manipulators": [{
                            "type": "basic",
                            "from": {
                                "key_code": "h",
                                "modifiers": { "optional": ["any"] }
                            },
                            "to": [{ "key_code": "left_arrow" }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections[0].name, "Vim arrows")
        XCTAssertEqual(result.collections[0].mappings.count, 1)
        XCTAssertEqual(result.collections[0].mappings[0].input, "h")
        XCTAssertEqual(result.collections[0].mappings[0].action.outputString, "left")
    }

    // MARK: - Mandatory input modifiers

    func testRequiredModifiersCannotBecomeBareTriggers() throws {
        let key = #""key_code":"a""#
        let remap = #""to":[{"key_code":"b"}]"#
        let cases = [
            (key, "left_command", #""to":[{"key_code":"left_shift"}],"to_if_alone":[{"key_code":"b"}]"#),
            (#""simultaneous":[{"key_code":"a"},{"key_code":"s"}]"#, "left_shift", remap),
            (key, "fn", remap),
            (key, "left_command", remap),
            (key, "right_option", remap),
            (key, "left_control", #""to":[{"key_code":"b"},{"key_code":"c"}]"#),
            (key, "right_command", remap),
            (key, "unknown_modifier", #""to":[{"key_code":"b"},{"key_code":"c"}]"#),
            (#""consumer_key_code":"mute""#, "caps_lock", remap),
        ]

        for (trigger, modifier, actions) in cases {
            let required = modifier == "fn" ? ["left_control", modifier] : [modifier]
            let mandatory = try String(decoding: JSONEncoder().encode(required), as: UTF8.self)
            let json = #"""
            {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
                "description":"Mixed triggers",
                "manipulators":[
                    {"type":"basic","from":{\#(trigger),"modifiers":{"mandatory":\#(mandatory)}},\#(actions)},
                    {"type":"basic","from":{"key_code":"k","modifiers":{"optional":["any"]}},"to":[{"key_code":"up_arrow"}]}
                ]
            }]}}]}
            """#
            let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
            XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["k"], modifier)
            XCTAssertTrue(result.appKeymaps.isEmpty, modifier)
            XCTAssertTrue(result.launcherMappings.isEmpty, modifier)
            XCTAssertEqual(result.skippedRules.count, 1, modifier)
            let skipped = try XCTUnwrap(result.skippedRules.first)
            XCTAssertTrue(skipped.reason.contains(modifier), skipped.reason)
        }
    }

    // MARK: - Left Command trigger

    private func commandTriggerResult(_ manipulators: String, simple: String = "[]") throws -> KarabinerConversionResult {
        let json = #"""
        {"profiles":[{"name":"Default","simple_modifications":\#(simple),"complex_modifications":{"rules":[{
            "description":"Command trigger","manipulators":[\#(manipulators)]
        }]}}]}
        """#
        return try service.convert(data: Data(json.utf8), profileIndex: 0)
    }

    func testLeftCommandWithOptionalShiftImportsAsConsumedModifierTrigger() throws {
        for optional in [#"["shift"]"#, #"["left_shift","right_shift"]"#] {
            let result = try commandTriggerResult(#"""
            {"type":"basic","from":{"key_code":"a","modifiers":{"mandatory":["left_command"],"optional":\#(optional)}},"to":[{"key_code":"b"}]},
            {"type":"basic","from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]}
            """#)
            XCTAssertTrue(result.skippedRules.isEmpty, optional)
            let mappings = result.collections.flatMap(\.mappings)
            XCTAssertEqual(mappings.map(\.input), ["a", "q"])
            XCTAssertEqual(
                mappings[0].action,
                .rawKanata("(switch ((and (input real lmet) (not (input real rmet) (input real lctl) (input real rctl) "
                    + "(input real lalt) (input real ralt)))) (unmod-consume (lmet) b) break () a break)")
            )
        }
    }

    func testEveryOtherRequiredModifierShapeStaysRefused() throws {
        func trigger(
            key: String = #""key_code":"a""#, mandatory: String = #"["left_command"]"#,
            optional: String = #","optional":["shift"]"#, to: String = #"[{"key_code":"b"}]"#, extra: String = ""
        ) -> String {
            #"{"type":"basic","from":{\#(key),"modifiers":{"mandatory":\#(mandatory)\#(optional)}},"to":\#(to)\#(extra)}"#
        }
        let refused = [
            trigger(optional: ""), trigger(optional: #","optional":[]"#),
            trigger(optional: #","optional":["any"]"#), trigger(optional: #","optional":["left_shift"]"#),
            trigger(optional: #","optional":["shift","caps_lock"]"#),
            trigger(mandatory: #"["right_command"]"#), trigger(mandatory: #"["command"]"#),
            trigger(mandatory: #"["left_control"]"#), trigger(mandatory: #"["left_option"]"#),
            trigger(mandatory: #"["left_shift"]"#), trigger(mandatory: #"["left_command","left_option"]"#),
            trigger(key: #""key_code":"spacebar""#), trigger(key: #""key_code":"left_option""#),
            trigger(key: #""consumer_key_code":"mute""#),
            trigger(to: #"[{"key_code":"b","modifiers":["left_shift"]}]"#),
            trigger(to: #"[{"key_code":"return_or_enter"}]"#), trigger(to: #"[{"key_code":"left_shift"}]"#),
            trigger(to: #"[{"key_code":"b"},{"key_code":"c"}]"#), trigger(to: #"[{"key_code":"b","lazy":true}]"#),
            trigger(to: #"[{"key_code":"b","repeat":false}]"#),
            trigger(extra: #","to_if_alone":[{"key_code":"c"}]"#),
            trigger(extra: #","conditions":[{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}]"#),
        ]
        for manipulator in refused {
            let result = try commandTriggerResult(manipulator)
            XCTAssertTrue(result.collections.isEmpty, manipulator)
            XCTAssertTrue(result.appKeymaps.isEmpty, manipulator)
            XCTAssertEqual(result.skippedRules.count, 1, manipulator)
        }
    }

    func testCommandTriggerIsRefusedWhenAnotherImportedRuleUsesItsKey() throws {
        let trigger = #"{"from":{"key_code":"a","modifiers":{"mandatory":["left_command"],"optional":["shift"]}},"to":[{"key_code":"b"}]}"#
        let plain = #"{"from":{"key_code":"a","modifiers":{"optional":["any"]}},"to":[{"key_code":"c"}]}"#
        for manipulators in ["\(trigger),\(plain)", "\(plain),\(trigger)", "\(trigger),\(trigger)"] {
            let result = try commandTriggerResult(manipulators)
            let actions = result.collections.flatMap(\.mappings).map(\.action)
            XCTAssertFalse(actions.contains { $0.outputString.contains("unmod-consume") }, manipulators)
            XCTAssertTrue(result.skippedRules.contains { $0.reason.contains("left_command") }, manipulators)
        }
        let kept = try commandTriggerResult("\(trigger),\(plain)")
        XCTAssertEqual(kept.collections.flatMap(\.mappings).map(\.action), [.keystroke(key: "c")])

        let simple = try commandTriggerResult(trigger, simple: #"[{"from":{"key_code":"a"},"to":[{"key_code":"c"}]}]"#)
        XCTAssertEqual(simple.collections.flatMap(\.mappings).map(\.input), ["a"])
        XCTAssertEqual(simple.skippedRules.count, 1)
    }

    func testCommandTriggerIsRefusedWhenAnotherRuleChangesShortcutModifiers() throws {
        let trigger = #"{"from":{"key_code":"a","modifiers":{"mandatory":["left_command"],"optional":["shift"]}},"to":[{"key_code":"b"}]}"#
        func rule(_ from: String, _ actions: String) -> String {
            #"{"from":{"key_code":"\#(from)","modifiers":{"optional":["any"]}},\#(actions)}"#
        }
        let swap = #"[{"from":{"key_code":"left_control"},"to":[{"key_code":"left_command"}]}]"#
        let cases = [
            (trigger, swap),
            ("\(trigger),\(rule("caps_lock", #""to":[{"key_code":"left_command"}]"#))", "[]"),
            ("\(trigger),\(rule("f", #""to":[{"key_code":"left_control"}],"to_if_alone":[{"key_code":"f"}]"#))", "[]"),
            ("\(trigger),\(rule("w", #""to":[{"key_code":"c","modifiers":["left_option"]}]"#))", "[]"),
            ("\(trigger),{\"from\":{\"simultaneous\":[{\"key_code\":\"j\"},{\"key_code\":\"a\"}],\"modifiers\":{\"optional\":[\"any\"]}},\"to\":[{\"key_code\":\"escape\"}]}", "[]"),
        ]
        for (manipulators, simple) in cases {
            let result = try commandTriggerResult(manipulators, simple: simple)
            let mappings = result.collections.flatMap(\.mappings)
            XCTAssertFalse(mappings.isEmpty, manipulators)
            XCTAssertFalse(mappings.contains { $0.action.outputString.contains("unmod-consume") }, manipulators)
            XCTAssertTrue(result.skippedRules.contains { $0.reason.contains("left_command") }, manipulators)
        }
        // Shift and ordinary keys elsewhere do not disturb the trigger.
        let kept = try commandTriggerResult("\(trigger),\(rule("w", #""to":[{"key_code":"c","modifiers":["left_shift"]}]"#))")
        XCTAssertTrue(kept.skippedRules.isEmpty)
        XCTAssertEqual(kept.collections.flatMap(\.mappings).count, 2)
    }

    // MARK: - Loose JSON that Karabiner itself accepts

    private func convert(_ json: String) throws -> KarabinerConversionResult {
        try service.convert(data: Data(json.utf8), profileIndex: nil)
    }

    func testSimpleModificationAcceptsSingleObjectAndOldDictionaryForms() throws {
        let single = try convert(#"{"profiles":[{"name":"P","simple_modifications":[{"from":{"key_code":"caps_lock"},"to":{"key_code":"escape"}}]}]}"#)
        XCTAssertEqual(single.collections.flatMap(\.mappings).map(\.input), ["caps"])
        XCTAssertTrue(single.skippedRules.isEmpty)

        let dictionary = try convert(#"{"profiles":[{"name":"P","simple_modifications":{"caps_lock":"escape","right_option":"f18"}}]}"#)
        XCTAssertEqual(dictionary.collections.flatMap(\.mappings).count, 2)

        let empty = try convert(#"{"profiles":[{"name":"P","simple_modifications":{}}]}"#)
        XCTAssertTrue(empty.collections.isEmpty)
        XCTAssertTrue(empty.skippedRules.isEmpty)
    }

    func testComplexRuleAcceptsSingleValuesWhereListsAreAllowed() throws {
        let result = try convert(#"""
        {"profiles":[{"name":"P","complex_modifications":{"rules":[{"description":"Loose","manipulators":[
            {"type":"basic","from":{"key_code":"h","modifiers":{"optional":"any"}},"to":{"key_code":"left_arrow"}},
            {"type":"basic","from":{"key_code":"j","modifiers":{"optional":["any"]}},"to":[{"key_code":"x","modifiers":"left_shift"}]},
            {"type":"basic","from":{"key_code":"f","modifiers":{"optional":["any"]}},"to":{"key_code":"left_control"},"to_if_alone":{"key_code":"f"}},
            {"type":"basic","from":{"key_code":"k","modifiers":{"mandatory":"left_control"}},"to":{"key_code":"up_arrow"}}
        ]}]}}]}
        """#)
        let mappings = result.collections.flatMap(\.mappings)
        XCTAssertEqual(mappings.map(\.input), ["h", "j", "f"])
        XCTAssertEqual(mappings[0].action.outputString, "left")
        XCTAssertEqual(mappings[1].action.outputString, "S-x")
        XCTAssertNotNil(mappings[2].behavior)
        // A single mandatory modifier is read as one, and still refused as before.
        XCTAssertEqual(result.skippedRules.count, 1)
        XCTAssertTrue(result.skippedRules[0].reason.contains("left_control"))
    }

    func testUnreadableRuleIsSkippedAndItsSiblingsImport() throws {
        let result = try convert(#"""
        {"profiles":[{"simple_modifications":[
            {"from":{"key_code":"caps_lock"},"to":[{"key_code":"escape"}]},
            {"from":"tab","to":[{"key_code":"escape"}]}
        ],"complex_modifications":{"rules":[{"description":"Mixed","manipulators":[
            {"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"key_code":"left_arrow"}]},
            {"type":"basic","from":{"key_code":"j","modifiers":["left_shift"]},"to":[{"key_code":"down_arrow"}]},
            {"type":"basic","from":{"key_code":"k","modifiers":{"optional":["any"]}},"to":[{"set_variable":{"name":"mode","expression":"mode + 1"}}]},
            {"type":"basic","from":{"key_code":"l","modifiers":{"optional":["any"]}},"to":[{"key_code":"right_arrow"}]}
        ]}]}}]}
        """#)
        XCTAssertEqual(result.profileName, "Unnamed profile")
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["caps", "h", "l"])
        XCTAssertEqual(
            result.skippedRules.map(\.reason),
            ["Could not read the field from", "Could not read the field from.modifiers", "Could not read the field to.set_variable.value"]
        )
    }

    func testListItemsThatAreNotObjectsAreSkippedWithoutHanging() throws {
        let result = try convert(#"""
        {"profiles":[{"name":"P","simple_modifications":["oops",null,[1],{"from":{"key_code":"caps_lock"},"to":[{"key_code":"escape"}]}],
          "complex_modifications":{"rules":[{"description":"Mixed","manipulators":[
            "oops", null, 7, [1, 2],
            {"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"key_code":"left_arrow"}]}
        ]}]}}]}
        """#)
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["caps", "h"])
        XCTAssertEqual(result.skippedRules.count, 7)
    }

    func testRuleFilesWithoutProfilesImportAsOneProfile() throws {
        let manipulator = #"{"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"key_code":"left_arrow"}]}"#
        let collection = try convert(#"{"title":"Vim keys","rules":[{"description":"Arrows","manipulators":[\#(manipulator)]}]}"#)
        XCTAssertEqual(collection.profileName, "Vim keys")
        XCTAssertEqual(collection.collections.map(\.name), ["Arrows"])

        let rule = try convert(#"{"description":"Arrows","manipulators":[\#(manipulator)]}"#)
        XCTAssertEqual(rule.collections.flatMap(\.mappings).map(\.input), ["h"])
    }

    func testFileThatIsNotAKarabinerConfigNamesTheField() {
        XCTAssertThrowsError(try convert(#"{"profiles":"none"}"#)) { error in
            XCTAssertTrue(error.localizedDescription.contains("profiles"), error.localizedDescription)
        }
        XCTAssertThrowsError(try convert(#"{"name":"not karabiner"}"#)) { error in
            XCTAssertTrue(error.localizedDescription.contains("profiles"), error.localizedDescription)
        }
    }

    // MARK: - Optional input modifiers

    func testOptionalModifiersAreCheckedBeforeRouting() throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Optional modifiers",
            "manipulators":[
                {"from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]},
                {"from":{"key_code":"w","modifiers":{"optional":[]}},"to":[{"key_code":"b"}]},
                {"from":{"key_code":"z"},"to":[{"key_code":"g"}]},
                {"from":{"key_code":"e","modifiers":{"optional":["shift"]}},"to":[{"key_code":"c"}],
                    "conditions":[{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}]},
                {"from":{"key_code":"r","modifiers":{"mandatory":["left_control"],"optional":["any"]}},"to":[{"key_code":"d"}]},
                {"from":{"key_code":"t","modifiers":{"optional":["any","option"]}},"to":[{"key_code":"f"},{"key_code":"g"}]},
                {"from":{"key_code":"y","modifiers":{"optional":["command"]}},"to":[{"shell_command":"open -a Safari"}]},
                {"from":{"key_code":"u","modifiers":{"optional":["any"]}},"to":[{"shell_command":"open -a Safari"}]},
                {"from":{"key_code":"i","modifiers":{"optional":["fn"]}},"to":[{"key_code":"left_control"}],"to_if_alone":[{"key_code":"escape"}]},
                {"from":{"simultaneous":[{"key_code":"j"},{"key_code":"k"}],"modifiers":{"optional":["left_shift"]}},"to":[{"key_code":"l"}]}
            ]
        }]}}]}
        """#
        let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
        // "any" with extras is still any. No list, an empty list, and fn alone
        // all mean "no modifiers", which is imported with a note.
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["q", "w", "z", "t", "i"])
        XCTAssertTrue(result.appKeymaps.isEmpty)
        XCTAssertTrue(result.launcherMappings.isEmpty)
        XCTAssertEqual(result.warnings, [
            "'Optional modifiers' applies only with no modifiers held in Karabiner. KeyPath also applies it while modifiers are held.",
        ])
        let skipped = result.skippedRules
        let expected = ["shift", "left_control", "Launcher", "Launcher", "left_shift"]
        XCTAssertEqual(skipped.count, expected.count)
        for (rule, modifiers) in zip(skipped, expected) {
            XCTAssertTrue(rule.reason.contains(modifiers), rule.reason)
        }
    }

    func testEveryModifierListedOneByOneMeansAny() throws {
        func result(_ optional: String) throws -> KarabinerConversionResult {
            try convert(#"{"description":"R","manipulators":[{"type":"basic","from":{"key_code":"h","modifiers":{"optional":\#(optional)}},"to":[{"key_code":"left_arrow"}]}]}"#)
        }
        let sided = #"["caps_lock","left_command","left_control","left_option","left_shift","right_command","right_control","right_option","right_shift"]"#
        for all in [sided, #"["command","control","option","shift"]"#, #"["left_gui","right_gui","control","left_alt","right_alt","shift"]"#] {
            let imported = try result(all)
            XCTAssertEqual(imported.collections.flatMap(\.mappings).map(\.input), ["h"], all)
            XCTAssertTrue(imported.warnings.isEmpty, all)
        }
        // One side missing is not "any".
        let partial = try result(#"["left_command","control","option","shift"]"#)
        XCTAssertTrue(partial.collections.isEmpty)
        XCTAssertEqual(partial.skippedRules.count, 1)
        // Caps Lock alone allows no real modifier.
        let caps = try result(#"["caps_lock"]"#)
        XCTAssertEqual(caps.collections.flatMap(\.mappings).map(\.input), ["h"])
        XCTAssertEqual(caps.warnings.count, 1)
    }

    func testNoModifierNoteIsOnlyAddedWhenSomethingWasImported() throws {
        // Skipped inside the conversion: a tap-hold cannot be app-specific.
        let skipped = try convert(#"""
        {"description":"R","manipulators":[{"type":"basic","from":{"key_code":"caps_lock"},
          "to":[{"key_code":"left_control"}],"to_if_alone":[{"key_code":"escape"}],
          "conditions":[{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}]}]}
        """#)
        XCTAssertEqual(skipped.skippedRules.count, 1)
        XCTAssertEqual(skipped.warnings.filter { $0.contains("no modifiers held") }, [])

        // Produces neither a mapping nor a skip: sets a variable nothing reads.
        let nothing = try convert(#"{"description":"R","manipulators":[{"type":"basic","from":{"key_code":"f1"},"to":[{"set_variable":{"name":"x","value":1}}]}]}"#)
        XCTAssertTrue(nothing.collections.flatMap(\.mappings).isEmpty)
        XCTAssertEqual(nothing.warnings.filter { $0.contains("no modifiers held") }, [])

        // App-specific and imported: the note applies.
        let app = try convert(#"""
        {"description":"R","manipulators":[{"type":"basic","from":{"key_code":"h"},"to":[{"key_code":"left_arrow"}],
          "conditions":[{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}]}]}
        """#)
        XCTAssertEqual(app.appKeymaps.count, 1)
        XCTAssertEqual(app.warnings.filter { $0.contains("no modifiers held") }.count, 1)
    }

    func testPlainlyWrittenBundleIdentifiersNameOneApp() throws {
        func imported(_ pattern: String) throws -> KarabinerConversionResult {
            let escaped = pattern.replacingOccurrences(of: "\\", with: "\\\\")
            return try convert(
                #"{"description":"R","manipulators":[{"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"key_code":"left_arrow"}],"conditions":[{"type":"frontmost_application_if","bundle_identifiers":["\#(escaped)"]}]}]}"#
            )
        }
        func apps(_ pattern: String) throws -> [String] {
            try imported(pattern).appKeymaps.map(\.mapping.bundleIdentifier)
        }
        // Only the exact form matches one app in Karabiner; the others get a note.
        XCTAssertEqual(try imported(#"^com\.google\.Chrome$"#).warnings, [])
        XCTAssertEqual(
            try imported("com.google.Chrome").warnings,
            ["'R' applies in com.google.Chrome only. In Karabiner, 'com.google.Chrome' also matches any app whose bundle ID contains it."]
        )
        XCTAssertEqual(try imported("com.apple.*").warnings, [])
        for pattern in [#"^com\.apple\.finder$"#, "com.apple.finder", "^com.apple.finder", #"com\.apple\.finder$"#, "^com.apple.finder$"] {
            XCTAssertEqual(try apps(pattern), ["com.apple.finder"], pattern)
        }
        // A single word, a prefix, a wildcard or alternation could match several apps.
        for pattern in ["finder", #"^com\.vmware\.proxyApp\."#, "com.apple.*", #"^com\.microsoft\.VSCode(Insiders)?$"#, "^com.apple.finder$|^org.mozilla.firefox$"] {
            XCTAssertEqual(try apps(pattern), [], pattern)
        }
    }

    // MARK: - Held layers

    private func layerKey(_ key: String, _ variable: String, extra: String = "") -> String {
        #"{"type":"basic","from":{"key_code":"\#(key)","modifiers":{"optional":["any"]}},"to":[{"set_variable":{"name":"\#(variable)","value":1}}],"to_after_key_up":[{"set_variable":{"name":"\#(variable)","value":0}}]\#(extra)}"#
    }

    private func layerRule(_ key: String, _ output: String, _ variable: String, extra: String = "") -> String {
        #"{"type":"basic","from":{"key_code":"\#(key)","modifiers":{"optional":["any"]\#(extra)}},"to":[{"key_code":"\#(output)"}],"conditions":[{"type":"variable_if","name":"\#(variable)","value":1}]}"#
    }

    func testLeavingOutALayerAlsoLeavesOutItsKey() throws {
        let result =
            try convert(
                #"{"description":"Nav","manipulators":[\#(layerKey("tab", "nav")),\#(layerRule("h", "left_arrow", "nav")),{"type":"basic","from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"w"}]}]}"#
            )
        let layer = try XCTUnwrap(result.collections.first { $0.targetLayer != .base })
        let all = Set(result.collections.map(\.id))
        XCTAssertEqual(KarabinerConverterService.collectionsToImport(from: result.collections, selected: all), result.collections)

        let withoutLayer = KarabinerConverterService.collectionsToImport(from: result.collections, selected: all.subtracting([layer.id]))
        XCTAssertEqual(withoutLayer.flatMap(\.mappings).map(\.input), ["q"])
        XCTAssertEqual(KarabinerConverterService.collectionsToImport(from: result.collections, selected: [layer.id]), [layer])
    }

    func testLayerKeyTapsForAsLongAsKarabinerDoes() throws {
        func holdTimeout(_ extra: String) throws -> Int? {
            let tap = #","to_if_alone":[{"key_code":"escape"}]"#
            let result = try convert(#"{"description":"Nav","manipulators":[\#(layerKey("tab", "nav", extra: tap + extra)),\#(layerRule("h", "left_arrow", "nav"))]}"#)
            guard case let .dualRole(behavior)? = result.collections.flatMap(\.mappings).first(where: { $0.input == "tab" })?.behavior else { return nil }
            return behavior.holdTimeout
        }
        XCTAssertEqual(try holdTimeout(""), 1000)
        XCTAssertEqual(try holdTimeout(#","parameters":{"basic.to_if_alone_timeout_milliseconds":300}"#), 300)
    }

    func testHeldLayerBecomesALayerCollectionWithItsKeyOnTheBaseLayer() throws {
        let result =
            try convert(
                #"{"description":"Nav","manipulators":[\#(layerKey("spacebar", "Nav Mode", extra: #","to_if_alone":[{"key_code":"spacebar"}]"#)),\#(layerRule("h", "left_arrow", "Nav Mode"))]}"#
            )
        XCTAssertTrue(result.skippedRules.isEmpty)
        let layer = try XCTUnwrap(result.collections.first { $0.targetLayer != .base })
        XCTAssertEqual(layer.targetLayer, .custom("kb_nav_mode"))
        XCTAssertEqual(layer.mappings.map(\.input), ["h"])
        let base = try XCTUnwrap(result.collections.first { $0.targetLayer == .base })
        XCTAssertEqual(base.mappings.map(\.input), ["spc"])
        guard case let .dualRole(key) = base.mappings[0].behavior else { return XCTFail("expected tap and hold") }
        XCTAssertEqual(key.holdAction.heldLayerName, "kb_nav_mode")
        XCTAssertEqual(key.tapAction, .keystroke(key: "spc"))
        XCTAssertTrue(key.activateHoldOnOtherKey)
    }

    func testLayerRulesAreSkippedWhenTheirLayerCannotBeTurnedOn() throws {
        // The layer key is a two-key press, which is not imported.
        let key = #"{"type":"basic","from":{"simultaneous":[{"key_code":"s"},{"key_code":"d"}]},"to":[{"set_variable":{"name":"sd","value":1}}],"to_after_key_up":[{"set_variable":{"name":"sd","value":0}}]}"#
        let result = try convert(#"{"description":"SD","manipulators":[\#(key),\#(layerRule("h", "left_arrow", "sd")),\#(layerRule("l", "right_arrow", "sd"))]}"#)
        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertEqual(result.skippedRules.map(\.reason), [
            "Only a single key can turn on the layer 'sd'",
            "The key that turns on the layer 'sd' could not be imported",
            "The key that turns on the layer 'sd' could not be imported",
        ])
    }

    func testLayerRulesKeyPathCannotExpressAreSkippedWithAReason() throws {
        let app = #"{"type":"basic","from":{"key_code":"j","modifiers":{"optional":["any"]}},"to":[{"key_code":"down_arrow"}],"conditions":[{"type":"variable_if","name":"nav","value":1},{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}]}"#
        let off = #"{"type":"basic","from":{"key_code":"k","modifiers":{"optional":["any"]}},"to":[{"key_code":"up_arrow"}],"conditions":[{"type":"variable_if","name":"nav","value":0}]}"#
        let busyKey = #"{"type":"basic","from":{"key_code":"f"},"to":[{"set_variable":{"name":"sym","value":1}},{"key_code":"left_shift"}],"to_after_key_up":[{"set_variable":{"name":"sym","value":0}}]}"#
        let result =
            try convert(
                #"{"description":"Nav","manipulators":[\#(layerKey("tab", "nav")),\#(layerRule("h", "left_arrow", "nav")),\#(layerRule("l", "right_arrow", "nav", extra: #","mandatory":["left_shift"]"#)),\#(app),\#(off),\#(busyKey)]}"#
            )
        let base = try XCTUnwrap(result.collections.first { $0.targetLayer == .base })
        XCTAssertEqual(base.mappings.map(\.input), ["tab"])
        // No tap action: the key only holds the layer.
        XCTAssertEqual(base.mappings[0].action.heldLayerName, "kb_nav")
        XCTAssertNil(base.mappings[0].behavior)
        XCTAssertEqual(result.collections.first { $0.targetLayer == .custom("kb_nav") }?.mappings.map(\.input), ["h"])
        let reasons = result.skippedRules.map(\.reason)
        XCTAssertEqual(reasons.count, 4)
        XCTAssertTrue(reasons[0].contains("required modifiers inside the layer 'nav'"), reasons[0])
        XCTAssertTrue(reasons[1].contains("another condition"), reasons[1])
        XCTAssertTrue(reasons[2].contains("No key holds 'nav' at the value"), reasons[2])
        XCTAssertTrue(reasons[3].contains("held, release or delayed"), reasons[3])
    }

    func testLayerRulesCountWhenDecidingWhetherACommandTriggerIsSafe() throws {
        let trigger = #"{"type":"basic","from":{"key_code":"a","modifiers":{"mandatory":["left_command"],"optional":["shift"]}},"to":[{"key_code":"b"}]}"#
        let optionArrow = #"{"type":"basic","from":{"key_code":"l","modifiers":{"optional":["any"]}},"to":[{"key_code":"right_arrow","modifiers":["left_option"]}],"conditions":[{"type":"variable_if","name":"nav","value":1}]}"#
        let withModifier = try convert(#"{"description":"R","manipulators":[\#(trigger),\#(layerKey("tab", "nav")),\#(optionArrow)]}"#)
        XCTAssertFalse(withModifier.collections.flatMap(\.mappings).contains { $0.action.outputString.contains("unmod-consume") })
        XCTAssertTrue(withModifier.skippedRules.contains { $0.reason.contains("changes Command, Control or Option") })

        let sameKey = try convert(#"{"description":"R","manipulators":[\#(trigger),\#(layerKey("tab", "nav")),\#(layerRule("a", "left_arrow", "nav"))]}"#)
        XCTAssertFalse(sameKey.collections.flatMap(\.mappings).contains { $0.action.outputString.contains("unmod-consume") })

        let unrelated = try convert(#"{"description":"R","manipulators":[\#(trigger),\#(layerKey("tab", "nav")),\#(layerRule("h", "left_arrow", "nav"))]}"#)
        XCTAssertTrue(unrelated.collections.flatMap(\.mappings).contains { $0.action.outputString.contains("unmod-consume") })
    }

    func testVariablesWithSimilarNamesGetSeparateLayers() throws {
        let result =
            try convert(
                #"{"description":"R","manipulators":[\#(layerKey("tab", "Nav Mode")),\#(layerKey("spacebar", "nav-mode")),\#(layerRule("h", "left_arrow", "Nav Mode")),\#(layerRule("h", "1", "nav-mode"))]}"#
            )
        let layers = result.collections.filter { $0.targetLayer != .base }
        XCTAssertEqual(Set(layers.map(\.targetLayer)), [.custom("kb_nav_mode"), .custom("kb_nav_mode_2")])
        XCTAssertEqual(layers.map(\.mappings.count), [1, 1])
        let holds = result.collections.first { $0.targetLayer == .base }?.mappings.compactMap(\.action.heldLayerName)
        XCTAssertEqual(Set(holds ?? []), ["kb_nav_mode", "kb_nav_mode_2"])
    }

    func testOnlyTheValueTheKeyHoldsBelongsToTheLayer() throws {
        let other = #"{"type":"basic","from":{"key_code":"j","modifiers":{"optional":["any"]}},"to":[{"key_code":"down_arrow"}],"conditions":[{"type":"variable_if","name":"nav","value":2}]}"#
        let result = try convert(#"{"description":"R","manipulators":[\#(layerKey("tab", "nav")),\#(layerRule("h", "left_arrow", "nav")),\#(other)]}"#)
        XCTAssertEqual(result.collections.first { $0.targetLayer != .base }?.mappings.map(\.input), ["h"])
        XCTAssertEqual(result.skippedRules.map(\.reason), ["No key holds 'nav' at the value this rule needs"])

        // Two keys hold the same variable at different values: a mode, not a layer.
        let second = #"{"type":"basic","from":{"key_code":"f"},"to":[{"set_variable":{"name":"mode","value":2}}],"to_after_key_up":[{"set_variable":{"name":"mode","value":0}}]}"#
        let modes = try convert(#"{"description":"R","manipulators":[\#(layerKey("tab", "mode")),\#(second),\#(layerRule("h", "left_arrow", "mode"))]}"#)
        XCTAssertTrue(modes.collections.isEmpty)
        XCTAssertEqual(modes.skippedRules.count, 3)
    }

    func testLayerKeyWithNoImportedRulesIsLeftAlone() throws {
        let mouse = #"{"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"mouse_key":{"x":-1}}],"conditions":[{"type":"variable_if","name":"mouse","value":1}]}"#
        let result = try convert(#"{"description":"R","manipulators":[\#(layerKey("tab", "mouse")),\#(mouse)]}"#)
        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertEqual(result.skippedRules.count, 2)
        XCTAssertTrue(result.skippedRules.contains { $0.reason.contains("so its key was left alone") })
    }

    func testLayerKeyThatAllowsNoModifiersGetsTheNote() throws {
        let key = #"{"type":"basic","from":{"key_code":"tab"},"to":[{"set_variable":{"name":"nav","value":1}}],"to_after_key_up":[{"set_variable":{"name":"nav","value":0}}]}"#
        let result = try convert(#"{"description":"Nav","manipulators":[\#(key),\#(layerRule("h", "left_arrow", "nav"))]}"#)
        XCTAssertEqual(result.collections.count, 2)
        XCTAssertEqual(result.warnings.filter { $0.contains("no modifiers held") }.count, 1)
    }

    func testKeysPressedTogetherInsideALayerAreSkipped() throws {
        let chord = #"{"type":"basic","from":{"simultaneous":[{"key_code":"s"},{"key_code":"d"}]},"to":[{"key_code":"escape"}],"conditions":[{"type":"variable_if","name":"nav","value":1}]}"#
        let result = try convert(#"{"description":"Nav","manipulators":[\#(layerKey("tab", "nav")),\#(layerRule("h", "left_arrow", "nav")),\#(chord)]}"#)
        XCTAssertEqual(result.skippedRules.map(\.reason), ["Keys pressed together cannot be limited to the layer 'nav'"])
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input).sorted(), ["h", "tab"])
    }

    func testDroppedLayerKeyLeavesNoNote() throws {
        let key = #"{"type":"basic","from":{"key_code":"tab"},"to":[{"set_variable":{"name":"nav","value":1}}],"to_after_key_up":[{"set_variable":{"name":"nav","value":0}}]}"#
        let mouse = #"{"type":"basic","from":{"key_code":"h","modifiers":{"optional":["any"]}},"to":[{"mouse_key":{"x":-1500}}],"conditions":[{"type":"variable_if","name":"nav","value":1}]}"#
        let result = try convert(#"{"description":"Nav","manipulators":[\#(key),\#(mouse)]}"#)
        XCTAssertTrue(result.collections.flatMap(\.mappings).isEmpty)
        XCTAssertTrue(result.warnings.filter { $0.contains("no modifiers held") }.isEmpty)
    }

    func testLayerNamesUseOnlyASCIILettersAndDigits() throws {
        let key = #"{"type":"basic","from":{"key_code":"tab","modifiers":{"optional":["any"]}},"to":[{"set_variable":{"name":"nav²é","value":1}}],"to_after_key_up":[{"set_variable":{"name":"nav²é","value":0}}]}"#
        let result = try convert(#"{"description":"Nav","manipulators":[\#(key),\#(layerRule("h", "left_arrow", "nav²é"))]}"#)
        let layer = try XCTUnwrap(result.collections.first { $0.name.hasPrefix("Karabiner layer") })
        XCTAssertEqual(layer.targetLayer, .custom("kb_nav__"))
    }

    func testOptionalListDoesNotHideAnUnsupportedAction() throws {
        func skipReason(optional: String) throws -> String {
            let json = #"""
            {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
                "description":"Unsupported sequence",
                "manipulators":[{
                    "from":{"key_code":"q","modifiers":{"optional":\#(optional)}},
                    "to":[{"key_code":"a"},{"shell_command":"open -a Safari"}]
                }]
            }]}}]}
            """#
            let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
            return try XCTUnwrap(result.skippedRules.first).reason
        }
        XCTAssertEqual(try skipReason(optional: #"["shift"]"#), try skipReason(optional: "[]"))
    }

    // MARK: - Dual Role

    func testDualRoleConversion() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Caps Lock dual role",
                        "manipulators": [{
                            "type": "basic",
                            "from": { "key_code": "caps_lock", "modifiers": { "optional": ["any"] } },
                            "to": [{ "key_code": "left_control" }],
                            "to_if_alone": [{ "key_code": "escape" }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        let mapping = result.collections[0].mappings[0]
        XCTAssertEqual(mapping.input, "caps")

        if case let .dualRole(behavior) = mapping.behavior {
            XCTAssertEqual(behavior.tapAction, .keystroke(key: "esc"))
            XCTAssertEqual(behavior.holdAction, .keystroke(key: "lctl"))
        } else {
            XCTFail("Expected dual role behavior")
        }
    }

    // MARK: - Chord (Simultaneous)

    func testChordConversion() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "JK to Escape",
                        "manipulators": [{
                            "type": "basic",
                            "from": {
                                "key_code": "j",
                                "modifiers": { "optional": ["any"] },
                                "simultaneous": [{ "key_code": "k" }]
                            },
                            "to": [{ "key_code": "escape" }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        let mapping = result.collections[0].mappings[0]

        if case let .chord(behavior) = mapping.behavior {
            XCTAssertTrue(behavior.keys.contains("j"))
            XCTAssertTrue(behavior.keys.contains("k"))
            XCTAssertEqual(behavior.output, .keystroke(key: "esc"))
        } else {
            XCTFail("Expected chord behavior")
        }
    }

    // MARK: - Macro (Multi-key To)

    func testMacroConversion() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Copy-Paste macro",
                        "manipulators": [{
                            "type": "basic",
                            "from": {
                                "key_code": "v",
                                "modifiers": { "optional": ["any"] }
                            },
                            "to": [
                                { "key_code": "c", "modifiers": ["left_command"] },
                                { "key_code": "v", "modifiers": ["left_command"] }
                            ]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        let mapping = result.collections[0].mappings[0]

        if case let .macro(behavior) = mapping.behavior {
            XCTAssertEqual(behavior.outputs.count, 2)
            XCTAssertEqual(behavior.outputs[0], "M-c")
            XCTAssertEqual(behavior.outputs[1], "M-v")
        } else {
            XCTFail("Expected macro behavior")
        }
    }

    func testUnrepresentableOutputsSkipOnlyTheirManipulator() throws {
        let cases = [
            #""to":[{"key_code":"b"},{"key_code":"future_key"},{"key_code":"c"}]"#,
            #""to":[{"key_code":"b"},{"consumer_key_code":"future_media"}]"#,
            #""to":[{"key_code":"b"},{"pointing_button":"button1"}]"#,
            #""to":[{"key_code":"b"},{"shell_command":"open -a Safari"}]"#,
            #""to":[{"key_code":"b","shell_command":"open -a Safari"}]"#,
            #""to":[{"shell_command":"open -a Safari","modifiers":["left_command"]}]"#,
            #""to":[{"shell_command":"open -a Safari"}],"to_if_alone":[{"key_code":"b"}]"#,
            #""to":[{"key_code":"b","modifiers":["left_shift","fn"]}]"#,
            #""to":[{"key_code":"b"},{"key_code":"c","modifiers":["right_command"]}]"#,
            #""to":[{"key_code":"b"}],"to_after_key_up":[{"key_code":"c"}]"#,
            #""to":[{"key_code":"b"}],"to_if_held_down":[{"key_code":"c"}]"#,
            #""to":[{"key_code":"b"}],"to_delayed_action":{"to_if_invoked":[{"key_code":"c"}]}"#,
            #""to":[{"key_code":"b"}],"to_if_alone":[{"key_code":"c"},{"key_code":"d"}]"#,
            #""to":[{"key_code":"b"}],"to_if_alone":[{"key_code":"future_key"}]"#
        ]
        for actions in cases {
            let json = #"""
            {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
                "description":"Mixed outputs",
                "manipulators":[
                    {"type":"basic","from":{"key_code":"a","modifiers":{"optional":["any"]}},\#(actions)},
                    {"type":"basic","from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]}
                ]
            }]}}]}
            """#
            let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
            XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["q"], actions)
            XCTAssertTrue(result.launcherMappings.isEmpty, actions)
            XCTAssertEqual(result.skippedRules.map(\.description), ["Mixed outputs"], actions)
        }
    }

    func testChordDoesNotBecomeSingleKeyLauncher() throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Chord launcher",
            "manipulators":[{
                "type":"basic","from":{"key_code":"a","simultaneous":[{"key_code":"s"},{"key_code":"d"}]},
                "to":[{"shell_command":"open -a Safari"}]
            }]
        }]}}]}
        """#
        let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertTrue(result.launcherMappings.isEmpty)
        XCTAssertEqual(result.skippedRules.map(\.description), ["Chord launcher"])
    }

    func testSimpleModificationsSkipModifiedKeysAndKeepBareSiblings() throws {
        let json = #"""
        {"profiles":[{"name":"Default","simple_modifications":[
            {"from":{"key_code":"a","modifiers":{"mandatory":["command"]}},"to":[{"key_code":"b"}]},
            {"from":{"key_code":"c","modifiers":["left_shift"]},"to":[{"key_code":"d"}]},
            {"from":{"key_code":"e"},"to":[{"key_code":"f","modifiers":["right_command"]}]},
            {"from":{"key_code":"g"},"to":[{"key_code":"h","modifiers":{"mandatory":["option"]}}]},
            {"from":{"key_code":"j","modifiers":{"mandatory":[],"optional":[]}},"to":[{"key_code":"k","modifiers":[]}]},
            {"from":{"key_code":"q"},"to":[{"key_code":"a"}]}
        ]}]}
        """#
        let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["j", "q"])
        XCTAssertEqual(result.skippedRules.count, 4)
    }

    func testSimpleModificationsDoNotKeepOnlyTheFirstOutput() throws {
        let json = #"""
        {"profiles":[{"name":"Default","simple_modifications":[
            {"from":{"key_code":"a"},"to":[{"key_code":"b"},{"key_code":"c"}]}
        ]}]}
        """#
        let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertEqual(result.skippedRules.count, 1)
    }

    // MARK: - Shell Command

    func testLauncherLayerCannotPreserveShellTriggers() throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Launcher triggers",
            "manipulators":[
                {"from":{"key_code":"s","modifiers":{"mandatory":["left_command","left_shift"]}},"to":[{"shell_command":"open -a Safari"}]},
                {"from":{"key_code":"g"},"to":[{"shell_command":"open https://example.com"}]},
                {"from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]}
            ]
        }]}}]}
        """#
        let result = try service.convert(data: Data(json.utf8), profileIndex: 0)
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["q"])
        XCTAssertTrue(result.launcherMappings.isEmpty)
        XCTAssertEqual(result.skippedRules.count, 2)
        XCTAssertTrue(result.skippedRules.allSatisfy { $0.reason.contains("Launcher") })
    }

    // MARK: - App-Specific Rules

    func testAppSpecificRule() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Chrome shortcuts",
                        "manipulators": [{
                            "type": "basic",
                            "from": { "key_code": "j", "modifiers": { "optional": ["any"] } },
                            "to": [{ "key_code": "down_arrow" }],
                            "conditions": [{
                                "type": "frontmost_application_if",
                                "bundle_identifiers": ["^com\\\\.google\\\\.Chrome$", "^com\\\\.apple\\\\.Safari$"]
                            }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertTrue(result.skippedRules.isEmpty)
        XCTAssertEqual(result.appKeymaps.map(\.mapping.bundleIdentifier), ["com.google.Chrome", "com.apple.Safari"])
        let keymap = try XCTUnwrap(result.appKeymaps.first)
        XCTAssertEqual(keymap.mapping.bundleIdentifier, "com.google.Chrome")
        XCTAssertEqual(keymap.overrides.count, 1)
        XCTAssertEqual(keymap.overrides[0].inputKey, "j")
        XCTAssertEqual(keymap.overrides[0].action.outputString, "down")
    }

    func testUnsupportedConditionsSkipTheAffectedManipulator() throws {
        let app = #"{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$"]}"#
        let exclusion = #"{"type":"frontmost_application_unless","bundle_identifiers":["com.apple.Terminal"]}"#
        let remap = #""to": [{"key_code":"down_arrow"}]"#
        let cases: [(conditions: String, actions: String, reason: String)] = [
            (#"{"type":"device_if","identifiers":[{"vendor_id":1452}]}"#, remap, "device_if"),
            (#"{"type":"input_source_if","input_sources":[{"language":"en"}]}"#, remap, "input_source_if"),
            (#"{"type":"variable_if","name":"nav","value":1}"#, remap, "variable_if"),
            (#"{"type":"future_condition"}"#, remap, "future_condition"),
            (exclusion, remap, "frontmost_application_unless"),
            (app + "," + exclusion, remap, "frontmost_application_unless"),
            (app + "," + app, remap, "multiple app conditions"),
            (#"{"type":"frontmost_application_if","file_paths":["/Terminal$"]}"#, remap, "file paths"),
            (#"{"type":"frontmost_application_if","bundle_identifiers":[]}"#, remap, "no bundle identifiers"),
            (#"{"type":"frontmost_application_if","bundle_identifiers":["^com\\.apple\\.Terminal$","^com\\.google\\.(Chrome|Chromium)$"]}"#,
             remap, "exact bundle identifier"),
            (app, #""to": [{"shell_command":"open -a Safari"}]"#, "Launcher shortcuts"),
            (app, remap + #", "to_if_alone": [{"key_code":"spacebar"}]"#, "app-specific rule"),
            ("", #""to": [{"key_code":"down_arrow","conditions":[{"type":"variable_if","name":"nav","value":1}]}]"#,
             "output action")
        ]

        for (conditions, actions, reason) in cases {
            let json = #"""
            {
                "profiles": [{
                    "name": "Default",
                    "complex_modifications": {
                        "rules": [{
                            "description": "Mixed rules",
                            "manipulators": [
                                {"type":"basic","from":{"key_code":"j","modifiers":{"optional":["any"]}},"conditions":[\#(conditions)],\#(actions)},
                                {"type":"basic","from":{"key_code":"k","modifiers":{"optional":["any"]}},"to":[{"key_code":"up_arrow"}]}
                            ]
                        }]
                    }
                }]
            }
            """#
            let result = try service.convert(data: Data(json.utf8), profileIndex: 0)

            XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["k"], reason)
            XCTAssertTrue(result.appKeymaps.isEmpty, reason)
            XCTAssertTrue(result.launcherMappings.isEmpty, reason)
            XCTAssertEqual(result.skippedRules.count, 1, reason)
            let skipped = try XCTUnwrap(result.skippedRules.first)
            XCTAssertEqual(skipped.description, "Mixed rules")
            XCTAssertTrue(skipped.reason.contains(reason), skipped.reason)
        }
    }

    // MARK: - Skipped Rules

    func testMouseKeySkipped() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Mouse keys",
                        "manipulators": [{
                            "type": "basic",
                            "from": { "key_code": "j" },
                            "to": [{ "mouse_key": { "y": 1536 } }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertTrue(result.collections.isEmpty || result.collections[0].mappings.isEmpty)
        XCTAssertFalse(result.skippedRules.isEmpty)
        XCTAssertTrue(result.skippedRules[0].reason.contains("Mouse"))
    }

    func testUnknownKeySkipped() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "simple_modifications": [{
                    "from": { "key_code": "totally_fake_key" },
                    "to": [{ "key_code": "escape" }]
                }]
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertFalse(result.skippedRules.isEmpty)
        XCTAssertTrue(result.skippedRules[0].reason.contains("Unknown"))
    }

    // MARK: - Disabled Rules

    func testDisabledRulesSkipped() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "complex_modifications": {
                    "rules": [{
                        "description": "Disabled rule",
                        "enabled": false,
                        "manipulators": [{
                            "type": "basic",
                            "from": { "key_code": "a", "modifiers": { "optional": ["any"] } },
                            "to": [{ "key_code": "b" }]
                        }]
                    }]
                }
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertTrue(result.collections.isEmpty)
    }

    // MARK: - Profile Selection

    func testSelectedProfileUsedByDefault() throws {
        let json = """
        {
            "profiles": [
                {
                    "name": "First",
                    "selected": false,
                    "simple_modifications": [{
                        "from": { "key_code": "a" },
                        "to": [{ "key_code": "b" }]
                    }]
                },
                {
                    "name": "Second",
                    "selected": true,
                    "simple_modifications": [{
                        "from": { "key_code": "c" },
                        "to": [{ "key_code": "d" }]
                    }]
                }
            ]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: nil)

        XCTAssertEqual(result.profileName, "Second")
        XCTAssertEqual(result.collections[0].mappings[0].input, "c")
    }

    // MARK: - Consumer Key Codes

    func testConsumerKeySimpleModification() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "simple_modifications": [{
                    "from": { "consumer_key_code": "volume_increment" },
                    "to": [{ "consumer_key_code": "volume_decrement" }]
                }]
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections[0].mappings[0].input, "volu")
        XCTAssertEqual(result.collections[0].mappings[0].action.outputString, "vold")
    }

    // MARK: - Metadata

    func testImportedCollectionMetadata() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "simple_modifications": [{
                    "from": { "key_code": "caps_lock" },
                    "to": [{ "key_code": "escape" }]
                }]
            }]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try service.convert(data: data, profileIndex: 0)

        let collection = result.collections[0]
        XCTAssertEqual(collection.category, .custom)
        XCTAssertTrue(collection.tags.contains("karabiner"))
        XCTAssertTrue(collection.tags.contains("imported"))
        XCTAssertEqual(collection.icon, "arrow.right.arrow.left")
    }

    // MARK: - File Too Large

    func testFileTooLargeThrows() {
        let data = Data(repeating: 0, count: 11 * 1024 * 1024)
        do {
            _ = try service.convert(data: data, profileIndex: nil)
            XCTFail("Should throw for oversized file")
        } catch let error as KarabinerImportError {
            if case .fileTooLarge = error {} else {
                XCTFail("Expected fileTooLarge, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

// MARK: - Variable Value Tests

final class KarabinerVariableValueTests: XCTestCase {
    func testIsOn() {
        XCTAssertTrue(KarabinerVariableValue.int(1).isOn)
        XCTAssertFalse(KarabinerVariableValue.int(0).isOn)
        XCTAssertTrue(KarabinerVariableValue.bool(true).isOn)
        XCTAssertFalse(KarabinerVariableValue.bool(false).isOn)
        XCTAssertTrue(KarabinerVariableValue.string("active").isOn)
        XCTAssertFalse(KarabinerVariableValue.string("").isOn)
        XCTAssertFalse(KarabinerVariableValue.string("0").isOn)
    }

    func testDecoding() throws {
        let intJSON = "1".data(using: .utf8)!
        let intVal = try JSONDecoder().decode(KarabinerVariableValue.self, from: intJSON)
        XCTAssertEqual(intVal, .int(1))

        let strJSON = "\"hello\"".data(using: .utf8)!
        let strVal = try JSONDecoder().decode(KarabinerVariableValue.self, from: strJSON)
        XCTAssertEqual(strVal, .string("hello"))
    }
}
