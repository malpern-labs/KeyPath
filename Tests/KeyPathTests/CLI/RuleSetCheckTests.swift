@testable import KeyPathAppKit
@testable import KeyPathCLI
import KeyPathCLICommon
@testable import KeyPathCLISupport
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// No command may save a change that the engine would refuse, and a change that
/// adds no problem must still work when the saved rules are already broken.
@MainActor
final class RuleSetCheckTests: KeyPathTestCase {
    private func withFixture(_ body: (CLIStoreFixture) async throws -> Void) async throws {
        let fixture = try CLIStoreFixture()
        do { try await body(fixture) } catch { try? fixture.remove(); throw error }
        try fixture.remove()
    }

    private func rule(_ input: String, _ output: String = "a", on: Bool = true) -> CustomRule {
        CustomRule(input: input, action: .keystroke(key: output), isEnabled: on)
    }

    private func collection(_ name: String, _ input: String, on: Bool = true) -> RuleCollection {
        RuleCollection(name: name, summary: "", category: .custom,
                       mappings: [KeyMapping(input: input, action: .keystroke(key: "b"))], isEnabled: on)
    }

    private func run<Result: Sendable>(
        _ fixture: CLIStoreFixture, engine: @escaping RuleSetCheck.Engine = StandInEngine.answer,
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Result
    ) async throws -> Result {
        try await CLIConfigurationOperation.run(configDirectory: fixture.directory.path, engine: engine, body)
    }

    /// Runs `body`, which must be refused and leave both files as they were.
    private func refusal(
        _ fixture: CLIStoreFixture, engine: @escaping RuleSetCheck.Engine = StandInEngine.answer, line: UInt = #line,
        _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> some Sendable
    ) async throws -> CLIError {
        let files = ["CustomRules.json", "RuleCollections.json", "AppKeymaps.json"].map { fixture.directory.appendingPathComponent($0) }
        let before = files.map { try? Data(contentsOf: $0) }
        do {
            _ = try await run(fixture, engine: engine, body)
        } catch {
            XCTAssertEqual(files.map { try? Data(contentsOf: $0) }, before, "A refused change was saved", line: line)
            return try XCTUnwrap(KeyPathCLI.refusal(from: error), "Not reported as a refusal: \(error)", line: line)
        }
        XCTFail("The change was saved", line: line)
        throw CancellationError()
    }

    // MARK: - The two faults

    func testEnsureRefusesAnUnknownKeyTheWayAddDoes() async throws {
        try await withFixture { fixture in
            for args in [["capps", "esc"], ["capps", "esc", "--dry-run"]] {
                let command = try RuleEnsure.parse(args + ["--quiet"])
                let error = try await refusal(fixture) { try await command.run(facade: $0.rules, config: $0.config) }
                XCTAssertEqual(error.code, .validation)
                XCTAssertEqual(error.message, CLIError.invalidKey("capps", label: "input").message)
                XCTAssertEqual(error.details, ["Refused: capps → esc. Nothing was saved."])
            }
            let hold = try RuleEnsure.parse(["f13", "a", "--hold", "bogus", "--quiet"])
            let error = try await refusal(fixture) { try await hold.run(facade: $0.rules, config: $0.config) }
            XCTAssertEqual(error.message, "Invalid hold key: 'bogus'")
        }
    }

    func testOneBadRowRefusesTheWholeFileAndIsNamed() async throws {
        try await withFixture { fixture in
            let error = try await refusal(fixture) {
                try await $0.rules.ensureRules([("f13", "a"), ("capps", "esc"), ("f14", "a")].map {
                    RulesFacade.remapRule(input: $0.0, output: $0.1)
                })
            }
            XCTAssertEqual(error.details, ["Refused: capps → esc. Nothing was saved."])
        }
    }

    func testImportRefusesAKeyThatARuleUses() async throws {
        try await withFixture { fixture in
            try await fixture.collections.saveCollections([])
            try await fixture.rules.saveRules([rule("f13")])
            let clash = CLIExportedCollection(from: collection("Imported", "f13"))
            for dryRun in [true, false] {
                let error = try await refusal(fixture) { try await $0.collections.importCollection(clash, dryRun: dryRun) }
                XCTAssertEqual(error.code, .conflict)
                XCTAssertEqual(error.message, "Key 'f13' is already used by f13 → a. Nothing was saved.")
                XCTAssertTrue(error.details?.first?.contains("Imported") == true, "\(error)")
            }
            // Off, it claims nothing.
            let off = CLIExportedCollection(from: collection("Imported", "f13", on: false))
            _ = try await run(fixture) { try await $0.collections.importCollection(off) }
        }
    }

    func testImportRefusesAnUnknownKeyAndTheLeadersKey() async throws {
        try await withFixture { fixture in
            // The collection chose Tab, but the preference is not changed until the next apply.
            var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
            leader.isEnabled = true
            leader.configuration.updateSelectedOutput("tab")
            try await fixture.collections.saveCollections([leader])
            let typo = CLIExportedCollection(from: collection("Typo", "capps"))
            let error = try await refusal(fixture) { try await $0.collections.importCollection(typo) }
            XCTAssertEqual(error.details, ["Refused: Typo. Nothing was saved."])
            let onTab = CLIExportedCollection(from: collection("Mine", "tab"))
            let conflict = try await refusal(fixture) { try await $0.collections.importCollection(onTab) }
            XCTAssertEqual(conflict.code, .conflict)
        }
    }

    /// App rules are saved first, so the collections must be checked before them.
    func testARefusedKarabinerImportSavesNoAppRulesEither() async throws {
        try await withFixture { fixture in
            try await fixture.collections.saveCollections([])
            try await fixture.rules.saveRules([rule("f13")])
            var converted = CLIKarabinerImportResult(
                profileName: "P", collections: [CLIExportedCollection(from: collection("Imported", "f13"))],
                appRules: [], skippedRules: [], warnings: []
            )
            converted.appKeymaps = [AppKeymap(
                mapping: AppKeyMapping(bundleIdentifier: "com.example.app", displayName: "Example", virtualKeyName: "vk_example"),
                overrides: [AppKeyOverride(inputKey: "f15", action: .keystroke(key: "c"))]
            )]
            let result = converted
            for flag in ["--apply", "--dry-run"] {
                let command = try ImportKarabiner.parse(["unused.json", flag, "--quiet"])
                let error = try await refusal(fixture) { try await command.save(result, operation: $0) }
                XCTAssertEqual(error.code, .conflict)
            }
        }
    }

    // MARK: - Rules that were already broken

    private func breakRules(_ fixture: CLIStoreFixture) async throws {
        try await fixture.collections.saveCollections([collection("One", "f20"), collection("Two", "f20"), collection("Fine", "f21")])
        try await fixture.rules.saveRules([rule("capps"), rule("f18"), rule("cappz", on: false)])
    }

    func testABrokenSetCanStillBeRepairedAndChanged() async throws {
        let fine = CLIExportedCollection(from: collection("More", "f22"))
        let changes: [(String, @Sendable (CLIConfigurationOperation) async throws -> Void)] = [
            ("add", { _ = try await $0.rules.addSimpleRemap(input: "f13", output: "a") }),
            ("replace", { _ = try await $0.rules.addRule(input: "f18", action: .keystroke(key: "c"), onConflict: .replace) }),
            ("disable", { let change = try await $0.rules.disableRule(input: "capps"); XCTAssertNotNil(change) }),
            ("disable another", { let change = try await $0.rules.disableRule(input: "f18"); XCTAssertNotNil(change) }),
            ("remove", { let change = try await $0.rules.removeRemap(input: "capps"); XCTAssertNotNil(change) }),
            ("rename", { let old = try await $0.collections.renameCollection(nameOrId: "One", newName: "Other"); XCTAssertEqual(old, "One") }),
            ("reorder", { let moved = try await $0.collections.reorderCollection(nameOrId: "Two", position: 0); XCTAssertTrue(moved) }),
            ("create", { _ = try await $0.collections.createCollection(name: "New", category: nil, summary: nil) }),
            ("import", {
                _ = try await $0.collections.importCollection(fine)
            }),
        ]
        for (name, change) in changes {
            try await withFixture { fixture in
                try await breakRules(fixture)
                do { try await run(fixture, change) } catch { XCTFail("\(name): \(error)") }
            }
        }
    }

    func testABrokenSetRefusesAnotherProblem() async throws {
        try await withFixture { fixture in
            try await breakRules(fixture)
            let typed = try await refusal(fixture) { try await $0.rules.addSimpleRemap(input: "bogus", output: "a") }
            XCTAssertEqual(typed.details, ["Refused: bogus → a. Nothing was saved."])
            let enabled = try await refusal(fixture) { try await $0.rules.enableRule(input: "cappz") }
            XCTAssertEqual(enabled.message, "Invalid input key: 'cappz'")
        }
    }

    /// A damaged app rules file stops every configuration. It must not hide a typo or block a good rule.
    func testADamagedFileElsewhereNeitherBlocksNorHides() async throws {
        try await withFixture { fixture in
            try Data("{bad".utf8).write(to: fixture.directory.appendingPathComponent("AppKeymaps.json"))
            try await run(fixture) { try await $0.rules.addSimpleRemap(input: "f13", output: "a") }
            _ = try await refusal(fixture) { try await $0.rules.addSimpleRemap(input: "capps", output: "a") }
        }
    }

    func testARuleCanBeTurnedOffWhileTheCollectionsAreDamaged() async throws {
        try await withFixture { fixture in
            try await fixture.rules.saveRules([rule("f13")])
            try await Data("{bad".utf8).write(to: fixture.collections.persistenceURL)
            let change = try await run(fixture) { try await $0.rules.disableRule(input: "f13") }
            XCTAssertNotNil(change)
            do {
                _ = try await run(fixture) { try await $0.rules.enableRule(input: "f13") }
                XCTFail("Turned on a rule that could not be checked")
            } catch is RuleSourceUnreadableError {}
        }
    }

    // MARK: - No engine

    func testWithoutTheEngineOnlyTurningOffIsSaved() async throws {
        try await withFixture { fixture in
            try await fixture.collections.saveCollections([])
            try await fixture.rules.saveRules([rule("f13"), rule("f14")])
            let error = try await refusal(fixture, engine: StandInEngine.missing) {
                try await $0.rules.addSimpleRemap(input: "f15", output: "a")
            }
            XCTAssertEqual(error.code, .serviceUnreachable)
            XCTAssertTrue(error.message.contains("couldn't check") && error.message.contains("library not found at"), error.message)
            XCTAssertTrue(error.message.hasSuffix("Nothing was saved."))
            _ = try await run(fixture, engine: StandInEngine.missing) {
                _ = try await $0.rules.disableRule(input: "f13")
                _ = try await $0.rules.removeRemap(input: "f14")
            }
            let left = await fixture.rules.loadRules()
            XCTAssertEqual(left.map(\.isEnabled), [false])
        }
    }

    // MARK: - What the engine is asked

    /// The engine gets a temporary file, so a relative include would never be found.
    func testAppRulesAreInTheTextTheEngineGets() async throws {
        try await withFixture { fixture in
            let keymap = AppKeymap(
                mapping: AppKeyMapping(bundleIdentifier: "com.example.app", displayName: "Example", virtualKeyName: "vk_example"),
                overrides: [AppKeyOverride(inputKey: "f15", action: .keystroke(key: "c"))]
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode([keymap]).write(to: fixture.directory.appendingPathComponent("AppKeymaps.json"))
            try await run(fixture, engine: { content in
                content.contains("\n(include") || !content.contains("vk_example") ? .invalid(reason: StandInEngine.refusal) : .valid
            }) { try await $0.rules.addSimpleRemap(input: "f13", output: "a") }

            try requireRealEngine()
            _ = try await run(fixture) { try await $0.config.applyConfiguration(dryRun: true) }
        }
    }

    private func requireRealEngine() throws {
        try SessionBridgeTestFixture.requireAvailable()
        guard ProcessInfo.processInfo.environment["KEYPATH_SESSION_TEST_BRIDGE_PATH"] != nil else {
            throw XCTSkip("Needs KEYPATH_SESSION_TEST_BRIDGE_PATH")
        }
    }

    /// The stand-in must answer as the real engine does, in the same words.
    func testTheStandInAgreesWithTheRealEngine() async throws {
        try requireRealEngine()
        try await withFixture { fixture in
            try await fixture.collections.saveCollections([])
            let service = ConfigurationService.sessionTestService(configDirectory: fixture.directory.path)
            let rules = (StandInEngine.refusedKeys + ["f13"]).map { rule($0) }
                + [RulesFacade.remapRule(input: "f13", output: "a", hold: "bogus"), rule("f13", "M-c"), rule("f13", "C-A-x"),
                   rule("f13", "a b"), rule("f13", "(layer-while-held foo)")]
            for rule in rules {
                let content = try await service.generateConfiguration(
                    ruleCollections: [], customRules: [rule], leaderKeyPreference: .default
                ).content
                let real = await service.engineAnswer(content)
                let standIn = await StandInEngine.answer(content)
                XCTAssertEqual(real, standIn, rule.displayTitle)
            }
        }
    }

    // MARK: - The guard

    /// The compiler lets only `RuleSetCheck.swift` make an `AcceptedRuleSet`, and a
    /// `CheckedEdit` only from one. Inside that file, only `accept` may, after the check.
    func testRulesAreAcceptedInOnePlace() throws {
        let lines = try LintScanner.matchingLines(
            under: LintScanner.path("Sources"), patterns: [#"AcceptedRuleSet(\.init)?\("#]
        )
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.first?.hasSuffix("return AcceptedRuleSet(ruleSet([], true))") == true)
        for facade in ["RulesFacade", "CollectionsFacade"] {
            let inits = try LintScanner.matchingLines(
                in: LintScanner.path("Sources/KeyPathRulesCore/\(facade).swift"), patterns: [#"init\(.*original: Data"#]
            )
            XCTAssertEqual(inits.count, 1, facade)
            XCTAssertTrue(inits.first?.hasSuffix("fileprivate init(_ accepted: AcceptedRuleSet, original: Data?) {") == true, facade)
        }
    }

    // MARK: - Import and export

    func testImportReadsLayerNamesAsOtherCommandsDo() async throws {
        func exported(_ layer: String) throws -> CLIExportedCollection {
            let json = #"{"name":"L","summary":"","category":"custom","isEnabled":true,"targetLayer":"\#(layer)","mappings":[]}"#
            return try JSONDecoder().decode(CLIExportedCollection.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try exported("Navigation").toRuleCollection().targetLayer, .navigation)
        XCTAssertEqual(try exported("Work").toRuleCollection().targetLayer, .custom("work"))
        try await withFixture { fixture in
            let bad = try exported("my layer")
            let error = try await refusal(fixture) { try await $0.collections.importCollection(bad) }
            XCTAssertEqual(error.code, .validation)
            XCTAssertTrue(error.message.contains("my layer"))
        }
    }

    /// A stored field that export forgets is lost on import: a layer arrived with no key to open it.
    func testExportCarriesEveryStoredField() throws {
        func fields(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap(\.label))
        }
        let mapping = KeyMapping(
            input: "h", action: .keystroke(key: "left"), shiftedOutput: "a", ctrlOutput: "b", description: "Left", sectionBreak: true,
            sectionLabel: "Arrows", behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "h"), holdAction: .keystroke(key: "lctl"))),
            deviceOverrides: [DeviceKeyOverride(deviceHash: "0x1", output: .keystroke(key: "c"))]
        )
        let layer = RuleCollectionLayer.custom("work")
        let collection = RuleCollection(
            name: "Work", summary: "S", category: .productivity, mappings: [mapping], isEnabled: false, icon: "star", tags: ["t"],
            targetLayer: layer, momentaryActivator: MomentaryActivator(input: "f13", targetLayer: layer), activationHint: "Hold F13",
            configuration: .table, windowKeyConvention: .vim, windowSnappingActivationMode: .leader,
            functionKeyMode: .function
        )
        let exported = CLIExportedCollection(from: collection)
        XCTAssertEqual(fields(collection).subtracting(["id", "isSystemDefault", "owningPackID"]), fields(exported))
        XCTAssertEqual(fields(mapping).subtracting(["id"]), fields(exported.mappings[0]))

        let decoded = try JSONDecoder().decode(CLIExportedCollection.self, from: JSONEncoder().encode(exported))
        let restored = try decoded.toRuleCollection()
        func values(_ value: Any, without skipped: Set<String>) -> [String: String] {
            Dictionary(uniqueKeysWithValues: Mirror(reflecting: value).children.compactMap { child in
                child.label.flatMap { skipped.contains($0) ? nil : ($0, String(describing: child.value)) }
            })
        }
        XCTAssertEqual(values(restored, without: ["id", "mappings"]), values(collection, without: ["id", "mappings"]))
        XCTAssertEqual(values(restored.mappings[0], without: ["id"]), values(mapping, without: ["id"]))
    }
}
