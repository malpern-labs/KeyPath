@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CLIKarabinerImportTests: XCTestCase {
    private var facade: CollectionsFacade!
    private var fixture: CLIStoreFixture!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try CLIStoreFixture()
        facade = CollectionsFacade(store: fixture.collections)
    }

    override func tearDown() async throws {
        facade = nil
        try fixture?.remove()
        fixture = nil
        try await super.tearDown()
    }

    // MARK: - Simple Modifications

    func testSimpleModificationImport() throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "selected": true,
                "simple_modifications": [
                    {
                        "from": {"key_code": "caps_lock"},
                        "to": [{"key_code": "escape"}]
                    }
                ]
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.profileName, "Default")
        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections.first?.name, "Karabiner Simple Remaps")
        XCTAssertEqual(result.collections.first?.mappings.count, 1)
        XCTAssertEqual(result.collections.first?.mappings.first?.input, "caps")
    }

    // MARK: - App Rules

    func testAppRulesAreListedAndKeptForImport() throws {
        let json = """
        {"profiles":[{"name":"Apps","selected":true,"complex_modifications":{"rules":[{
            "description":"Finder only",
            "manipulators":[{"type":"basic","from":{"key_code":"s"},"to":[{"key_code":"a"}],
                "conditions":[{"type":"frontmost_application_if","bundle_identifiers":["^com\\\\.apple\\\\.finder$"]}]}]
        }]}}]}
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.appRules.map(\.bundleIdentifier), ["com.apple.finder"])
        XCTAssertEqual(result.appRules.map(\.input), ["s"])
        XCTAssertEqual(result.appRules.map(\.output), ["a"])
        XCTAssertEqual(result.appKeymaps.map(\.overrides.count), [1])
        XCTAssertFalse(result.warnings.contains { $0.contains("GUI to configure app keymaps") })
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(result), encoding: .utf8))
        XCTAssertTrue(encoded.contains("\"appRules\""))
        XCTAssertFalse(encoded.contains("appKeymaps"))
    }

    // MARK: - Complex Modifications

    func testComplexModificationSimpleRemap() throws {
        let json = """
        {
            "profiles": [{
                "name": "Test",
                "selected": true,
                "complex_modifications": {
                    "rules": [{
                        "description": "Tab to Escape",
                        "manipulators": [{
                            "type": "basic",
                            "from": {"key_code": "tab", "modifiers": {"optional": ["any"]}},
                            "to": [{"key_code": "escape"}]
                        }]
                    }]
                }
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections.first?.name, "Tab to Escape")
        XCTAssertEqual(result.collections.first?.mappings.first?.input, "tab")
    }

    private func sourceKeys(in config: String) throws -> [String] {
        let start = try XCTUnwrap(config.range(of: "(defsrc\n"))
        let block = config[start.upperBound...].split(separator: "\n").prefix { $0 != ")" }
        return block.flatMap { line in
            line.prefix { $0 != ";" }.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    func testMandatoryInputPrefixesAreNotValidPhysicalSources() throws {
        try SessionBridgeTestFixture.requireAvailable()
        let path = fixture.directory.appendingPathComponent("candidate.kbd")
        // Reproduce the old conversion and verify why an output expression cannot
        // represent a required modifier on an input. The bare key is the control.
        for input in ["a", "C-a", "M-a", "A-a", "AG-a", "S-a", "M-S-a"] {
            let collection = RuleCollection(
                name: "Modifier probe", summary: "", category: .custom,
                mappings: [KeyMapping(input: input, action: .keystroke(key: "b"))]
            )
            let config = KanataConfiguration.generateFromCollections([collection], inputs: .init(navigationKeyCodes: []))
            let keys = try sourceKeys(in: config)
            XCTAssertTrue(keys.map { $0.lowercased() }.contains(input.lowercased()), "\(keys)")
            try config.write(to: path, atomically: true, encoding: .utf8)
            let result = KanataHostBridge.validateConfig(runtimeHost: SessionBridgeTestFixture.runtimeHost, configPath: path.path)
            if input == "a" {
                XCTAssertEqual(result, .valid)
            } else {
                guard case .invalid = result else {
                    XCTFail("Expected a rejected physical source for \(input), got \(result)")
                    continue
                }
            }
        }
    }

    // MARK: - Dual Role

    func testDualRoleImport() throws {
        let json = """
        {
            "profiles": [{
                "name": "Test",
                "selected": true,
                "complex_modifications": {
                    "rules": [{
                        "description": "Caps Lock dual role",
                        "manipulators": [{
                            "type": "basic",
                            "from": {"key_code": "caps_lock", "modifiers": {"optional": ["any"]}},
                            "to": [{"key_code": "left_control"}],
                            "to_if_alone": [{"key_code": "escape"}]
                        }]
                    }]
                }
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.collections.count, 1)
        let mapping = result.collections.first?.mappings.first
        XCTAssertNotNil(mapping?.behavior)
        if case .dualRole = mapping?.behavior {
            // Expected
        } else {
            XCTFail("Expected dualRole behavior, got \(String(describing: mapping?.behavior))")
        }
    }

    // MARK: - Macro

    func testPartialMacroIsExcludedFromPreview() throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Mixed outputs",
            "manipulators":[
                {"from":{"key_code":"a","modifiers":{"optional":["any"]}},"to":[{"key_code":"b"},{"key_code":"future_key"}]},
                {"from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]}
            ]
        }]}}]}
        """#
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["q"])
        XCTAssertEqual(result.skippedRules.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.skippedRules.first).reason.contains("2"))
    }

    func testMacroImport() throws {
        let json = """
        {
            "profiles": [{
                "name": "Test",
                "selected": true,
                "complex_modifications": {
                    "rules": [{
                        "description": "Macro sequence",
                        "manipulators": [{
                            "type": "basic",
                            "from": {
                                "key_code": "f1",
                                "modifiers": {"optional": ["any"]}
                            },
                            "to": [
                                {"key_code": "h"},
                                {"key_code": "i"}
                            ]
                        }]
                    }]
                }
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.collections.count, 1)
        let mapping = result.collections.first?.mappings.first
        XCTAssertNotNil(mapping?.behavior)
        if case let .macro(macro) = mapping?.behavior {
            XCTAssertEqual(macro.outputs, ["h", "i"])
        } else {
            XCTFail("Expected macro behavior")
        }
    }

    // MARK: - Skipped Rules

    func testMouseButtonSkipped() throws {
        let json = """
        {
            "profiles": [{
                "name": "Test",
                "selected": true,
                "complex_modifications": {
                    "rules": [{
                        "description": "Mouse remap",
                        "manipulators": [{
                            "type": "basic",
                            "from": {"pointing_button": "button4"},
                            "to": [{"key_code": "escape"}]
                        }]
                    }]
                }
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertTrue(result.collections.isEmpty || result.collections.allSatisfy(\.mappings.isEmpty))
        XCTAssertFalse(result.skippedRules.isEmpty)
        XCTAssertTrue(result.skippedRules.first?.reason.contains("Mouse") == true
            || result.skippedRules.first?.reason.contains("mouse") == true)
    }

    // MARK: - Collection Name Override

    func testCollectionNameMergesAll() throws {
        let json = """
        {
            "profiles": [{
                "name": "Test",
                "selected": true,
                "simple_modifications": [
                    {
                        "from": {"key_code": "caps_lock"},
                        "to": [{"key_code": "escape"}]
                    }
                ],
                "complex_modifications": {
                    "rules": [{
                        "description": "Tab remap",
                        "manipulators": [{
                            "type": "basic",
                            "from": {"key_code": "tab", "modifiers": {"optional": ["any"]}},
                            "to": [{"key_code": "escape"}]
                        }]
                    }]
                }
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: "My Merged Rules", profileIndex: nil)

        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections.first?.name, "My Merged Rules")
        XCTAssertEqual(result.collections.first?.mappings.count, 2)
    }

    // MARK: - Invalid JSON

    func testInvalidJSONThrows() {
        let data = Data("not json".utf8)

        XCTAssertThrowsError(try facade.importFromKarabiner(data: data, collectionName: nil, profileIndex: nil))
    }

    // MARK: - Complex Modifications File Format

    func testComplexModificationsFileFormat() throws {
        let json = """
        {
            "title": "My Custom Rules",
            "rules": [{
                "description": "A to B",
                "manipulators": [{
                    "type": "basic",
                    "from": {"key_code": "a", "modifiers": {"optional": ["any"]}},
                    "to": [{"key_code": "b"}]
                }]
            }]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)

        XCTAssertEqual(result.profileName, "My Custom Rules")
        XCTAssertEqual(result.collections.count, 1)
        XCTAssertEqual(result.collections.first?.mappings.first?.input, "a")
    }

    // MARK: - Profile Selection

    func testProfileSelection() throws {
        let json = """
        {
            "profiles": [
                {
                    "name": "Work",
                    "selected": false,
                    "simple_modifications": [
                        {
                            "from": {"key_code": "caps_lock"},
                            "to": [{"key_code": "escape"}]
                        }
                    ]
                },
                {
                    "name": "Gaming",
                    "selected": false,
                    "simple_modifications": [
                        {
                            "from": {"key_code": "caps_lock"},
                            "to": [{"key_code": "left_control"}]
                        }
                    ]
                }
            ]
        }
        """
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: 1)

        XCTAssertEqual(result.profileName, "Gaming")
    }

    // MARK: - Persist Import

    func testOptionalModifierPreviewMatchesSavedAndGeneratedRemaps() async throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Optional modifiers",
            "manipulators":[
                {"type":"basic","from":{"key_code":"q","modifiers":{"optional":["any"]}},"to":[{"key_code":"a"}]},
                {"type":"basic","from":{"key_code":"e","modifiers":{"optional":["shift"]}},"to":[{"key_code":"b"}]},
                {"type":"basic","from":{"key_code":"r","modifiers":{"mandatory":["left_control"],"optional":["any"]}},"to":[{"key_code":"c"}]},
                {"type":"basic","from":{"key_code":"t","modifiers":{"mandatory":["left_command"]}},"to":[{"key_code":"d"}]},
                {"type":"basic","from":{"key_code":"y"},"to":[{"key_code":"f"}]},
                {"type":"basic","from":{"key_code":"u","modifiers":{"optional":[]}},"to":[{"key_code":"g"}]}
            ]
        }]}}]}
        """#
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)
        XCTAssertEqual(result.collections.flatMap(\.mappings).map(\.input), ["q", "y", "u"])
        XCTAssertEqual(result.skippedRules.count, 3)

        let exported = try XCTUnwrap(result.collections.first)
        let imported = try await facade.importCollection(exported)
        let collections = await fixture.collections.loadCollections()
        let saved = try XCTUnwrap(collections.first { $0.name == imported.name })
        XCTAssertEqual(saved.mappings.map(\.input), ["q", "y", "u"])

        let config = KanataConfiguration.generateFromCollections([saved], inputs: .init(navigationKeyCodes: []))
        let path = fixture.directory.appendingPathComponent("keypath.kbd").path
        let rendered = try KanataConfiguration.parse(config, path: path, lastModified: .distantPast)
        XCTAssertEqual(rendered.keyMappings.first { $0.input == "q" }?.action, .keystroke(key: "a"))
        let defaults = KanataConfiguration.generateFromCollections([], inputs: .init(navigationKeyCodes: []))
        let expected = try sourceKeys(in: defaults) + ["q", "y", "u"]
        XCTAssertEqual(try sourceKeys(in: config).sorted(), expected.sorted())

        try SessionBridgeTestFixture.requireAvailable()
        try config.write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(KanataHostBridge.validateConfig(runtimeHost: SessionBridgeTestFixture.runtimeHost, configPath: path), .valid)
    }

    func testImportPersistsCollections() async throws {
        let json = """
        {
            "profiles": [{
                "name": "Default",
                "selected": true,
                "simple_modifications": [
                    {
                        "from": {"key_code": "caps_lock"},
                        "to": [{"key_code": "escape"}]
                    }
                ]
            }]
        }
        """
        let importResult = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: "Persisted Karabiner", profileIndex: nil)

        var imported: [CLIRuleCollection] = []
        for exported in importResult.collections {
            let col = try await facade.importCollection(exported, onConflict: .replace)
            imported.append(col)
        }

        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported.first?.name, "Persisted Karabiner")
        XCTAssertEqual(imported.first?.mappingCount, 1)
    }

    func testRejectedTriggersDoNotCreateAnEmptyReplacementCollection() throws {
        let json = #"""
        {"profiles":[{"name":"Default","complex_modifications":{"rules":[{
            "description":"Launch Safari","manipulators":[{
                "from":{"key_code":"s","modifiers":{"mandatory":["left_command","left_shift"]}},
                "to":[{"shell_command":"open -a Safari"}]
            }]
        }]}}]}
        """#
        let result = try facade.importFromKarabiner(data: Data(json.utf8), collectionName: "My Rules", profileIndex: nil)
        XCTAssertTrue(result.collections.isEmpty)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertTrue(try XCTUnwrap(result.skippedRules.first).reason.contains("Launcher"))
    }

    // MARK: - Profile Listing

    func testListKarabinerProfiles() throws {
        let json = """
        {
            "profiles": [
                {"name": "Default", "selected": true},
                {"name": "Gaming", "selected": false}
            ]
        }
        """
        let profiles = try facade.listKarabinerProfiles(data: Data(json.utf8))

        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles[0].name, "Default")
        XCTAssertTrue(profiles[0].isSelected)
        XCTAssertEqual(profiles[1].name, "Gaming")
        XCTAssertFalse(profiles[1].isSelected)
    }
}
