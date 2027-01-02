import ArgumentParser
@testable import KeyPathAppKit
@testable import KeyPathCLI
@testable import KeyPathCLISupport
import KeyPathCore
@testable import KeyPathRulesCore
import XCTest

/// Regression coverage for the real-world report: with the built-in "Home Row
/// Arrows" collection enabled (it claims `f` on the base layer as a momentary
/// layer activator), `keypath-cli rule add f --tap f --hold lsft --on-conflict
/// replace --apply` reported the rule as created, yet the generated kanata
/// config kept the collection's `layer_home-arrows_f` binding and the custom
/// `beh_base_f` binding never took effect.
///
/// Two separate facts, both verified here:
///  1. `AdmissionEngine.conflicts` *does* see this collision
///     (activator-vs-mapping, #667), so config generation refuses to build.
///  2. `RulesFacade.addRule` used to persist the rule anyway, because it only
///     ever compared against other custom rules — so the rule was reported as
///     created, could never be applied, and broke every later `apply` until it
///     was removed by hand.
@MainActor
final class CLIRuleCollectionConflictTests: XCTestCase {
    private func homeRowArrows() throws -> RuleCollection {
        let collection = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections()
                .first { $0.id == RuleCollectionIdentifier.homeRowArrows },
            "Catalog must contain the Home Row Arrows collection"
        )
        XCTAssertEqual(collection.momentaryActivator?.input, "f")
        XCTAssertEqual(collection.momentaryActivator?.sourceLayer, .base)
        return collection
    }

    private func tapHoldF() -> (action: KeyAction, behavior: MappingBehavior) {
        (
            .keystroke(key: "f"),
            .dualRole(DualRoleBehavior(
                tapAction: .keystroke(key: "f"),
                holdAction: .keystroke(key: "lsft"),
                tapTimeout: 200
            ))
        )
    }

    private func makeFacade(
        collections: [RuleCollection]
    ) throws -> (facade: RulesFacade, store: CustomRulesStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kp-rule-conflict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
        let facade = RulesFacade(store: store, collectionLoader: { collections })
        return (facade, store, directory)
    }

    private func runEnsure(_ args: [String], in directory: URL, leader: LeaderKeyPreference = .default) async throws {
        let command = try RuleEnsure.parse(args + ["--quiet"])
        try await withRules(in: directory, leader: leader) { try await command.run(facade: $0, config: $1) }
    }

    private func runAdd(_ args: [String], in directory: URL, leader: LeaderKeyPreference = .default) async throws {
        let command = try RuleAdd.parse(args + ["--quiet"])
        try await withRules(in: directory, leader: leader) { try await command.run(rules: $0, config: $1) }
    }

    private func runEnable(_ args: [String], in directory: URL) async throws {
        let command = try RuleEnable.parse(args + ["--quiet"])
        try await withRules(in: directory, leader: .default) { try await command.run(facade: $0, config: $1) }
    }

    private func runDisable(_ args: [String], in directory: URL) async throws {
        let command = try RuleDisable.parse(args + ["--quiet"])
        try await withRules(in: directory, leader: .default) { try await command.run(facade: $0, config: $1) }
    }

    private func runRemove(_ args: [String], in directory: URL) async throws {
        let command = try RuleRemove.parse(args + ["--quiet"])
        try await withRules(in: directory, leader: .default) { try await command.run(facade: $0, config: $1) }
    }

    /// `--layer` reaches the saved file through each command, not only its parser.
    func testLayerOptionReachesEachCommand() async throws {
        let fixture = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.store.saveRules([
            CustomRule(title: "Base", input: "f13", action: .keystroke(key: "a")),
            CustomRule(title: "Nav", input: "f13", action: .keystroke(key: "b"), targetLayer: .navigation)
        ])
        func saved() async throws -> [String] {
            try await fixture.store.loadForMutation().map { "\($0.title) \($0.isEnabled ? "on" : "off")" }
        }
        let args = ["f13", "--layer", "nav"]
        try await runDisable(args, in: fixture.directory)
        let disabled = try await saved()
        XCTAssertEqual(disabled, ["Base on", "Nav off"])
        try await runEnable(args, in: fixture.directory)
        let enabled = try await saved()
        XCTAssertEqual(enabled, ["Base on", "Nav on"])
        try await runRemove(args + ["--dry-run"], in: fixture.directory)
        let previewed = try await saved()
        XCTAssertEqual(previewed, ["Base on", "Nav on"])
        try await runRemove(args, in: fixture.directory)
        let removed = try await saved()
        XCTAssertEqual(removed, ["Base on"])
        let missing = [(runDisable, args), (runEnable, args), (runRemove, args), (runRemove, args + ["--dry-run"])]
        for (run, args) in missing {
            do {
                try await run(args, fixture.directory)
                XCTFail("used the Base rule instead: \(args)")
            } catch let code as ExitCode { XCTAssertEqual(code, CLIExitCode.notFound.exitCode) }
        }
        let after = try await saved()
        XCTAssertEqual(after, ["Base on"])
    }

    private func withRules(
        in directory: URL, leader: LeaderKeyPreference,
        _ body: @escaping @Sendable (RulesFacade, ConfigFacade) async throws -> Void
    ) async throws {
        // A gate without a directory makes no lock file in the real user's Library.
        let gate = ConfigurationOperationGate()
        let service = ConfigurationService(
            configDirectory: directory.path,
            ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
            customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")),
            operationGate: gate
        )
        try await gate.withOperation { permit in
            let config = ConfigFacade(
                configDirectory: directory.path, ruleCollectionLoader: { [] }, customRuleLoader: { [] },
                reloadHandler: { true },
                operation: CLIConfigurationOperation(
                    service: service, permit: permit, directory: directory.path,
                    installedPackTracker: InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json"))
                )
            )
            try await body(
                RulesFacade(
                    configDirectory: directory, gate: gate, permit: permit,
                    check: RuleSetCheck(directory: directory, service: { service }, leader: { leader }, engine: StandInEngine.answer)
                ), config
            )
        }
        let lock = ConfigurationOperationGate.lockFileURL(for: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path))
    }

    func testEnsureChecksEveryCollectionClaimBeforePreviewOrWrite() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let owner = RuleCollection(
            id: UUID(), name: "Alias", summary: "Owns Left Shift", category: .custom,
            mappings: [KeyMapping(input: "lsft", action: .keystroke(key: "a"))],
            isEnabled: true, isSystemDefault: false, icon: "square"
        )
        try await fixture.collections.saveCollections([arrows, owner])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let directory = fixture.directory
        let batch = directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"f14","output":"a","timeout":200},{"input":"f","output":"z","timeout":200}]"#.utf8).write(to: batch)
        let leader = LeaderKeyPreference(key: "f16", targetLayer: .navigation, enabled: true)
        for flags in [["--dry-run"], []] {
            for args in [["left shift", "z"], ["f16", "z"], ["f", "z"], ["f", "f", "--hold", "lsft"], ["--from-file", batch.path]] {
                do {
                    try await runEnsure(args + flags, in: directory, leader: leader)
                    XCTFail("Accepted a key owned by an enabled collection")
                } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
        arrows.isEnabled = false
        let reference = RuleCollection(
            id: RuleCollectionIdentifier.neovimTerminal, name: "Reference", summary: "App only", category: .custom,
            mappings: [KeyMapping(input: "f", action: .keystroke(key: "a"))]
        )
        try await fixture.collections.saveCollections([arrows, reference])
        try await runEnsure(["f", "z"], in: directory)
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.input), ["f13", "f"])
    }

    func testAddAndEnsureRefuseTheSameLeaderKeyWithoutWriting() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let directory = fixture.directory
        let leader = LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        for flags in [["--dry-run"], []] {
            do {
                try await runAdd(["tab", "z"] + flags, in: directory, leader: leader)
                XCTFail("add accepted the Leader key")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        do {
            try await runEnsure(["tab", "z"], in: directory, leader: leader)
            XCTFail("ensure accepted the Leader key")
        } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    /// Apply moves the Leader's activators to Tab in memory only. The app saves
    /// from the collections file, where Space still opens Navigation.
    func testAddAndEnsureRefuseTheOldAndTheNewLeaderKey() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var leader = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey }
        )
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("tab")
        let navigation = RuleCollection(
            id: UUID(), name: "Navigation", summary: "Opened by the Leader", category: .custom,
            mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))],
            isEnabled: true, targetLayer: .navigation,
            momentaryActivator: MomentaryActivator(input: "space", targetLayer: .navigation)
        )
        try await fixture.collections.saveCollections([leader, navigation])
        for current in ["space", "tab"] {
            let preference = LeaderKeyPreference(key: current, targetLayer: .navigation, enabled: true)
            for args in [["space", "esc"], ["tab", "z"]] {
                for run in [runAdd, runEnsure] {
                    do {
                        try await run(args, fixture.directory, preference)
                        XCTFail("Accepted \(args[0]) with the Leader on \(current)")
                    } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
                }
            }
        }
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.input), [])
    }

    func testEnsureChecksGeneratedNamesOfTapHoldRules() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let owner = RuleCollection(
            id: UUID(), name: "Tap-hold", summary: "Owns the generated name", category: .custom,
            mappings: [KeyMapping(input: "caps-lock", action: .keystroke(key: "a"), behavior: tapHoldF().behavior)],
            isEnabled: true
        )
        try await fixture.collections.saveCollections([owner])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"f14","output":"a","timeout":200},{"input":"caps_lock","output":"a","hold":"lsft","timeout":200}]"#.utf8)
            .write(to: batch)
        for flags in [["--dry-run"], []] {
            for args in [["caps_lock", "a", "--hold", "lsft"], ["--from-file", batch.path]] {
                do {
                    try await runEnsure(args + flags, in: fixture.directory)
                    XCTFail("Accepted a rule that generation refuses")
                } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testEnsureChecksEachRowOfABatchInTheOrderItIsSaved() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let owner = RuleCollection(
            id: UUID(), name: "Tap-hold", summary: "Owns the generated name", category: .custom,
            mappings: [KeyMapping(input: "caps-lock", action: .keystroke(key: "a"), behavior: tapHoldF().behavior)],
            isEnabled: true
        )
        try await fixture.collections.saveCollections([owner])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        // Every row must be valid by itself, even one that a later row replaces.
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"caps_lock","output":"a","hold":"lsft","timeout":200},{"input":"caps_lock","output":"z","timeout":200}]"#.utf8)
            .write(to: batch)
        for flags in [["--dry-run"], []] {
            do {
                try await runEnsure(["--from-file", batch.path] + flags, in: fixture.directory)
                XCTFail("Accepted a row that generation refuses")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureLeavesAMatchingRuleOnAnotherLayerAlone() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([
            CustomRule(input: "tab", action: .keystroke(key: "z"), targetLayer: .navigation)
        ])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let leader = LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        for flags in [["--dry-run"], []] {
            try await runEnsure(["tab", "z"] + flags, in: fixture.directory, leader: leader)
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testRuleCommandsRecoverAnInterruptedWriteBeforeSaving() async throws {
        for command in ["add", "ensure", "disable", "remove", "preview add", "preview ensure", "preview remove"] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            try await fixture.collections.saveCollections([])
            try await fixture.rules.saveRules([
                CustomRule(input: "f13", action: .keystroke(key: "a")), CustomRule(input: "f14", action: .keystroke(key: "a"))
            ])
            let file = await fixture.rules.persistenceURL
            let interrupted = try Data(contentsOf: file)
            try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
            let files = [
                "config": directory.appendingPathComponent("keypath.kbd"),
                "collections": directory.appendingPathComponent("RuleCollections.json"),
                "customRules": file,
                "deviceTargetingManifest": directory.appendingPathComponent("keypath-device-targeting.manifest")
            ]
            try Data("(defcfg)".utf8).write(to: XCTUnwrap(files["config"]))
            try Data().write(to: XCTUnwrap(files["deviceTargetingManifest"]))
            var contents = try files.mapValues { try Data(contentsOf: $0) }
            contents["customRules"] = interrupted
            _ = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .rules)
            let journal = RecoverableRuleWrite.journalURL(directory, scope: .rules)
            let flags = command.hasPrefix("preview") ? ["--dry-run"] : []
            let run = {
                switch command.split(separator: " ").last {
                case "add": try await self.runAdd(["f15", "b"] + flags, in: directory)
                case "ensure": try await self.runEnsure(["f15", "b"] + flags, in: directory)
                case "disable": try await self.runDisable(["f13"], in: directory)
                default: try await self.runRemove(["f13"] + flags, in: directory)
                }
            }
            if command.hasPrefix("preview") {
                do {
                    try await run()
                    XCTFail("Preview must refuse while recovery is pending")
                } catch { XCTAssertTrue(error.localizedDescription.contains("recovery")) }
                XCTAssertEqual(try Data(contentsOf: file), interrupted)
                XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
            } else {
                try await run()
                let saved = await fixture.rules.loadRules()
                let expected = switch command {
                case "disable": ["f13 off"]
                case "remove": [String]()
                default: ["f13 on", "f15 on"]
                }
                XCTAssertEqual(saved.map { "\($0.input) \($0.isEnabled ? "on" : "off")" }, expected, command)
                XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
            }
        }
    }

    func testEnsureAsksGenerationAboutChordsOnTheLeaderKey() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let sequences = RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .custom, mappings: [],
            isEnabled: true,
            configuration: .sequences(SequencesConfig(sequences: [
                SequenceDefinition(name: "Copy", keys: ["e"], action: .perform(.keystroke(key: "M-c")))
            ]))
        )
        try await fixture.collections.saveCollections([sequences])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"f14","output":"a","timeout":200},{"input":"space j","output":"z","timeout":200}]"#.utf8).write(to: batch)
        for flags in [["--dry-run"], []] {
            for args in [["space j", "z"], ["--from-file", batch.path]] {
                do {
                    try await runEnsure(args + flags, in: fixture.directory, leader: leader)
                    XCTFail("ensure accepted a chord that generation refuses")
                } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        // An unrelated unreadable file must not hide the conflict.
        try Data("not keymaps".utf8).write(to: fixture.directory.appendingPathComponent("AppKeymaps.json"))
        do {
            try await runEnsure(["space j", "z"], in: fixture.directory, leader: leader)
            XCTFail("An unreadable app keymaps file hid the conflict")
        } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
        XCTAssertEqual(try Data(contentsOf: file), before)
        // An unrelated rule is still accepted beside the same Sequences collection.
        try await runAdd(["f14", "a"], in: fixture.directory, leader: leader)
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.input), ["f13", "f14"])
    }

    func testEnsureDoesNotReportAConflictingSavedRuleAsUnchanged() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        try await fixture.collections.saveCollections([arrows])
        let file = await fixture.rules.persistenceURL
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"f14","output":"a","timeout":200},{"input":"f","output":"z","timeout":200}]"#.utf8).write(to: batch)
        for isEnabled in [true, false] {
            try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"), isEnabled: isEnabled)])
            let before = try Data(contentsOf: file)
            for args in [["f", "z"], ["--from-file", batch.path]] {
                for flags in [["--dry-run"], []] {
                    do {
                        try await runEnsure(args + flags, in: fixture.directory)
                        XCTFail("A rule that generation refuses was reported as unchanged")
                    } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
                    XCTAssertEqual(try Data(contentsOf: file), before)
                }
            }
        }
        // With the key free, ensure turns the saved rule on and keeps the rest of it.
        arrows.isEnabled = false
        try await fixture.collections.saveCollections([arrows])
        var rule = CustomRule(
            title: "Mine", input: "f", action: .keystroke(key: "z"), isEnabled: false, notes: "Keep", packSource: "pack"
        )
        try await fixture.rules.saveRules([rule])
        let stored = await fixture.rules.loadRules()
        rule = try XCTUnwrap(stored.first)
        try await runEnsure(["f", "z"], in: fixture.directory)
        rule.isEnabled = true
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved, [rule])
    }

    func testEnableRefusesAKeyACollectionOwnsWithoutWriting() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        try await fixture.collections.saveCollections([arrows])
        try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"), isEnabled: false)])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        do {
            try await runEnable(["f"], in: fixture.directory)
            XCTFail("Turned on a rule that generation refuses")
        } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
        XCTAssertEqual(try Data(contentsOf: file), before)
        arrows.isEnabled = false
        try await fixture.collections.saveCollections([arrows])
        try await runEnable(["f"], in: fixture.directory)
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.isEnabled), [true])
    }

    /// Keys pressed together have no order, so this is one rule under either spelling.
    func testEnsureReplacesAChordSavedInTheOtherOrder() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([CustomRule(input: "d s", action: .keystroke(key: "c"))])
        try await runEnsure(["s d", "b"], in: fixture.directory)
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.input), ["s d"])
        XCTAssertEqual(saved.map(\.action.outputString), ["b"])
    }

    /// A chord works on every layer, so these two rules claim the same slot.
    func testARepeatedRuleIDDoesNotHideAConflict() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let id = UUID()
        try await fixture.rules.saveRules([
            CustomRule(id: id, input: "s d", action: .keystroke(key: "b"), isEnabled: false),
            CustomRule(id: id, input: "d s", action: .keystroke(key: "c"), targetLayer: .navigation)
        ])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        for run in [{ try await self.runEnsure(["s d", "b"], in: fixture.directory) }, { try await self.runEnable(["s d"], in: fixture.directory) }] {
            do {
                try await run()
                XCTFail("Turned on a second rule for the same key")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureLeavesOneRuleWhenAKeyHasOneOnAndOneOff() async throws {
        let on = CustomRule(input: "a", action: .keystroke(key: "c"))
        let off = CustomRule(input: "a", action: .keystroke(key: "b"), isEnabled: false)
        for rules in [[off, on], [on, off]] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await fixture.collections.saveCollections([])
            try await fixture.rules.saveRules(rules)
            try await runEnsure(["a", "b"], in: fixture.directory)
            let saved = await fixture.rules.loadRules()
            XCTAssertEqual(saved.map(\.action), [.keystroke(key: "b")])
            XCTAssertEqual(saved.map(\.isEnabled), [true])
        }
    }

    /// One key can have a rule on each layer. Ensure changes the one on Base.
    /// A batch must check the same rule that it then changes.
    func testABatchChecksTheRuleItWillChange() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([
            CustomRule(input: "a", action: .keystroke(key: "b")),
            CustomRule(input: "a", action: .keystroke(key: "c"), isEnabled: false, targetLayer: .navigation)
        ])
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"a","output":"b","timeout":200},{"input":"a","output":"c","timeout":200}]"#.utf8).write(to: batch)
        let rows = ["b", "c"].map { EnsureSpec(input: "a", output: $0).rule }
        try await withRules(in: fixture.directory, leader: .default) { rules, _ in
            let outcomes = try await rules.ensureRules(rows, dryRun: true)
            XCTAssertEqual(outcomes, [.unchanged, .updated])
        }
        try await runEnsure(["--from-file", batch.path], in: fixture.directory)
        let saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.action), [.keystroke(key: "c"), .keystroke(key: "c")])
        XCTAssertEqual(saved.map(\.targetLayer), [.navigation, .base])
        XCTAssertEqual(saved.map(\.isEnabled), [false, true])
    }

    func testCommandsChangeOneLayerAtATime() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let rules = [CustomRule(input: "f13", action: .keystroke(key: "a")),
                     CustomRule(input: "f13", action: .keystroke(key: "b"), targetLayer: .navigation)]
        try await fixture.rules.saveRules(rules)
        try await runEnsure(["f13", "c"], in: fixture.directory)
        var saved = await fixture.rules.loadRules()
        XCTAssertEqual(Set(saved.map { "\($0.targetLayer.kanataName) \($0.action.outputString)" }), ["nav b", "base c"])
        try await runRemove(["f13"], in: fixture.directory)
        saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved.map(\.targetLayer), [.navigation])
        try await runRemove(["f13"], in: fixture.directory)
        saved = await fixture.rules.loadRules()
        XCTAssertEqual(saved, [])
    }

    func testEnsureComparesTheTapActionThatIsGenerated() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let behavior = DualRoleBehavior(tapAction: .keystroke(key: "c"), holdAction: .keystroke(key: "lsft"), tapTimeout: 200)
        for isEnabled in [true, false] {
            try await fixture.rules.saveRules([
                CustomRule(input: "a", action: .keystroke(key: "b"), isEnabled: isEnabled, behavior: .dualRole(behavior))
            ])
            try await runEnsure(["a", "b", "--hold", "lsft"], in: fixture.directory)
            let saved = await fixture.rules.loadRules()
            guard case let .dualRole(result) = saved.first?.behavior else { return XCTFail("Lost the hold") }
            XCTAssertEqual(result.tapActionString, "b")
            XCTAssertEqual(saved.map(\.isEnabled), [true])
        }
    }

    func testAddMatchesLayerNamesAsTheyAreSaved() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let owner = RuleCollection(
            id: UUID(), name: "Window", summary: "Owns F13", category: .custom,
            mappings: [KeyMapping(input: "f13", action: .keystroke(key: "a"))],
            isEnabled: true, targetLayer: .custom("window")
        )
        try await fixture.collections.saveCollections([owner])
        try await fixture.rules.saveRules([CustomRule(input: "f14", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        for flags in [["--dry-run"], []] {
            do {
                try await runAdd(["f13", "a", "--layer", "Window"] + flags, in: fixture.directory)
                XCTFail("Accepted a layer name that is saved as one already in use")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        for (text, layer) in [("Base", RuleCollectionLayer.base), ("Nav", .navigation), ("Navigation", .navigation), ("Window", .custom("window"))] {
            XCTAssertEqual(try JSONDecoder().decode(RuleCollectionLayer.self, from: JSONEncoder().encode(text)), layer)
        }
        // An edited file can hold the other spelling. Saving the first row would
        // rewrite it, so the batch must see the conflict before it saves anything.
        try await fixture.rules.saveRules([
            CustomRule(input: "f13", action: .keystroke(key: "a"), isEnabled: false, targetLayer: .custom("window"))
        ])
        let text = try String(contentsOf: file, encoding: .utf8)
        let edited = Data(text.replacingOccurrences(of: "\"window\"", with: "\"Window\"").utf8)
        XCTAssertNotEqual(edited, Data(text.utf8))
        try edited.write(to: file)
        let batch = fixture.directory.appendingPathComponent("rows.json")
        try Data(#"[{"input":"f14","output":"b","timeout":200},{"input":"f13","output":"a","timeout":200}]"#.utf8).write(to: batch)
        for flags in [["--dry-run"], []] {
            do {
                try await runEnsure(["--from-file", batch.path] + flags, in: fixture.directory)
                XCTFail("Missed the conflict until a row was saved")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), edited)
        }
    }

    /// The rule fills the layer a sequence opens, which turns the sequence on.
    /// Only then does the app shortcut on the Leader key matter.
    func testAddRefusesARuleThatTurnsOnASequenceBehindAnAppShortcut() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let sequences = RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .custom, mappings: [],
            isEnabled: true,
            configuration: .sequences(SequencesConfig(sequences: [
                SequenceDefinition(name: "Windows", keys: ["w"], action: .activateLayer(.custom("window")))
            ]))
        )
        try await fixture.rules.saveRules([CustomRule(input: "f14", action: .keystroke(key: "a"))])
        let keymaps = AppKeymapStore(fileURL: fixture.directory.appendingPathComponent("AppKeymaps.json"))
        let override = AppKeyOverride(inputKey: "ralt", action: .keystroke(key: "b"))
        try await keymaps.saveKeymaps([
            AppKeymap(bundleIdentifier: "com.example.app", displayName: "Example", overrides: [override])
        ])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let leader = LeaderKeyPreference(key: "ralt", targetLayer: .navigation, enabled: true)
        // A second sequence is already on, so the shortcut fails without the rule too.
        // The rule would still add the first sequence to that failure.
        var both = sequences
        both.configuration = .sequences(SequencesConfig(sequences: [
            SequenceDefinition(name: "Windows", keys: ["w"], action: .activateLayer(.custom("window"))),
            SequenceDefinition(name: "Copy", keys: ["w"], action: .perform(.keystroke(key: "M-c")))
        ]))
        for collection in [both, sequences] {
            try await fixture.collections.saveCollections([collection])
            do {
                try await runAdd(["f13", "a", "--layer", "window"], in: fixture.directory, leader: leader)
                XCTFail("Accepted a rule that generation refuses")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        // A rule on a layer that no sequence uses is not to blame.
        try await fixture.collections.saveCollections([both])
        try await runAdd(["f13", "a", "--layer", "other"], in: fixture.directory, leader: leader)
        try await fixture.rules.saveRules([CustomRule(input: "f14", action: .keystroke(key: "a"))])
        try await fixture.collections.saveCollections([sequences])
        try await keymaps.saveKeymaps([])
        try await runAdd(["f13", "a", "--layer", "window"], in: fixture.directory, leader: leader)
    }

    #if DEBUG // Other builds leave this menu out (HeldRules).
        /// The window manager menu is saved empty and filled while its app runs. The
        /// answer must be the same whether or not that app is running now.
        func testEnsureTreatsTheWindowManagerMenuAsFilled() async throws {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            var menu = try XCTUnwrap(
                RuleCollectionCatalog(hiding: []).defaultCollections().first { $0.id == RuleCollectionIdentifier.windowManagerMenu }
            )
            let sequences = RuleCollection(
                id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .custom, mappings: [],
                isEnabled: true,
                configuration: .sequences(SequencesConfig(sequences: [
                    SequenceDefinition(name: "Tiling", keys: ["t"], action: .activateLayer(.custom(WindowManagerMenu.layer)))
                ]))
            )
            try await fixture.rules.saveRules([])
            let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
            menu.isEnabled = true
            try await fixture.collections.saveCollections([menu, sequences])
            do {
                try await runEnsure(["space j", "z"], in: fixture.directory, leader: leader)
                XCTFail("Accepted a chord that stops the menu from loading")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            let refused = await fixture.rules.loadRules()
            XCTAssertEqual(refused, [])
            menu.isEnabled = false
            try await fixture.collections.saveCollections([menu, sequences])
            try await runEnsure(["space j", "z"], in: fixture.directory, leader: leader)

            // An app shortcut on the Leader already breaks the filled menu. This rule
            // would break the configuration without the app running as well.
            menu.isEnabled = true
            try await fixture.collections.saveCollections([menu, sequences])
            let kept = await fixture.rules.loadRules().filter { $0.input != "space j" }
            try await fixture.rules.saveRules(kept)
            try await AppKeymapStore(fileURL: fixture.directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps([
                AppKeymap(
                    bundleIdentifier: "com.example.app", displayName: "Example",
                    overrides: [AppKeyOverride(inputKey: "space", action: .keystroke(key: "b"))]
                )
            ])
            do {
                try await runAdd(["f13", "a", "--layer", WindowManagerMenu.layer], in: fixture.directory, leader: leader)
                XCTFail("Accepted a rule that breaks the configuration while the app is closed")
            } catch let error as ExitCode { XCTAssertEqual(error.rawValue, 4) }
            let unchanged = await fixture.rules.loadRules()
            XCTAssertEqual(unchanged, kept)
        }
    #endif

    func testRuleCommandsLeaveOtherInterruptedChangesForKeyPath() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let pending = Data("pending".utf8)
        for scope in [RecoverableRuleWrite.Scope.deviceRules, .appKeymaps] {
            let journal = RecoverableRuleWrite.journalURL(fixture.directory, scope: scope)
            try pending.write(to: journal)
            let runs: [() async throws -> Void] = [
                { try await self.runAdd(["f14", "a"], in: fixture.directory) },
                { try await self.runEnsure(["f14", "a"], in: fixture.directory) },
                { try await self.runEnsure(["f14", "a", "--dry-run"], in: fixture.directory) },
                { try await self.runEnable(["f13"], in: fixture.directory) },
                { try await self.runDisable(["f13"], in: fixture.directory) },
                { try await self.runRemove(["f13"], in: fixture.directory) }
            ] + (scope == .deviceRules ? [false, true] : []).map { dryRun in
                // Only KeyPath restarts the engine, so apply can't finish this either.
                { try await self.withRules(in: fixture.directory, leader: .default) { _ = try await $1.applyConfiguration(dryRun: dryRun) } }
            }
            for (index, run) in runs.enumerated() {
                do {
                    try await run()
                    XCTFail("Saved over an interrupted \(scope) change")
                } catch {
                    XCTAssertTrue(error.localizedDescription.contains("Open KeyPath"), "\(error)")
                    // An import saves before it applies, so apply can't say nothing was saved.
                    XCTAssertEqual(error.localizedDescription.contains("Nothing was saved"), index < 6, "\(error)")
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
                XCTAssertEqual(try Data(contentsOf: journal), pending)
            }
            try FileManager.default.removeItem(at: journal)
        }
    }

    func testABatchPreviewCountsARepeatedKeyAsAnUpdate() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let rows = ["b", "c", "c"].map { EnsureSpec(input: "a", output: $0).rule }
        try await withRules(in: fixture.directory, leader: .default) { rules, _ in
            let outcomes = try await rules.ensureRules(rows, dryRun: true)
            XCTAssertEqual(outcomes, [.created, .updated, .unchanged])
        }
    }

    func testAddPreviewShowsTheRuleThatWouldBeSaved() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([CustomRule(input: "a", action: .keystroke(key: "b"))])
        let file = await fixture.rules.persistenceURL
        let before = try Data(contentsOf: file)
        let requested = CLIRuleDetail.dryRunPreview(
            input: "a", action: .keystroke(key: "a"), behavior: tapHoldF().behavior,
            shiftedOutput: nil, title: nil, notes: nil, targetLayer: nil
        )
        for (strategy, outcome, tap) in [(CLIConflictStrategy.merge, "merge", "b"), (.replace, "replace", "a"), (.skip, "skip", "a")] {
            try await withRules(in: fixture.directory, leader: .default) { rules, _ in
                let result = try await rules.addRule(
                    input: "a", action: requested.action, behavior: requested.behavior, onConflict: strategy, dryRun: true
                )
                let preview = RuleAdd.preview(of: result, requested: requested)
                XCTAssertEqual(preview.outcome, outcome)
                XCTAssertFalse(preview.wouldCreate)
                XCTAssertEqual(preview.rule.action, .keystroke(key: tap))
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testAddAndEnsureLeaveAMalformedRulesFileAlone() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let file = await fixture.rules.persistenceURL
        let malformed = Data("not rules".utf8)
        try malformed.write(to: file)
        for run in [runAdd, runEnsure] {
            do {
                try await run(["f13", "a"], fixture.directory, .default)
                XCTFail("Saved over a rules file that could not be read")
            } catch is DecodingError {}
            XCTAssertEqual(try Data(contentsOf: file), malformed)
        }
    }

    // MARK: - The collision is real

    func testActivatorVersusCustomRuleIsDetectedAsAConflict() throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let rule = CustomRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        let conflicts = AdmissionEngine.mappingConflicts(
            in: [rule].asRuleCollections() + [arrows]
        )

        XCTAssertEqual(conflicts.count, 1, "Home Row Arrows' `f` activator collides with a base-layer `f` rule")
        XCTAssertEqual(conflicts.first?.inputKey, "f")
        XCTAssertTrue(
            conflicts.first?.conflictingCollections.contains("Home Row Arrows") ?? false,
            "The conflict must name the collection that owns the key"
        )
    }

    /// The silent drop itself: generation keeps the collection's activator and
    /// discards the custom rule's binding. This is why persisting the rule and
    /// reporting success is wrong — it can never take effect.
    func testGenerationKeepsTheActivatorAndDropsTheCustomBinding() throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let rule = CustomRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        let deduped = RuleCollectionDeduplicator.dedupe([rule].asRuleCollections() + [arrows])
        let config = KanataConfiguration.generateFromCollections(deduped)

        XCTAssertTrue(config.contains("layer_home-arrows_f"), "Collection activator survives")
        XCTAssertFalse(
            config.contains("@beh_base_f"),
            "The custom rule's binding is never referenced by a layer — it has no effect"
        )
    }

    // MARK: - addRule refuses instead of persisting a rule that can never apply

    func testAddRuleRefusesAKeyOwnedByAnEnabledCollection() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            _ = try await facade.addRule(
                input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior,
                onConflict: .replace
            )
            XCTFail("addRule must refuse a key an enabled collection already claims")
        } catch let error as CLICollectionConflictError {
            XCTAssertEqual(error.input, "f")
            XCTAssertEqual(
                error.collectionNames, ["Home Row Arrows"],
                "The error names the owning collection only, not the rejected rule itself"
            )
            XCTAssertFalse(error.explanation.isEmpty)
            XCTAssertTrue(
                error.description.contains("Home Row Arrows"),
                "The one-line message must name the collection: \(error.description)"
            )
        }

        let stored = await store.loadRules()
        XCTAssertTrue(stored.isEmpty, "Nothing may be persisted when the rule can never be applied")
    }

    func testAddRuleRefusesAKeyMappedByAnEnabledCollection() async throws {
        let capsCollection = try XCTUnwrap(
            RuleCollectionCatalog().defaultCollections()
                .first { $0.id == RuleCollectionIdentifier.capsLockRemap }
        )
        var enabled = capsCollection
        enabled.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [enabled])
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            _ = try await facade.addRule(input: "caps", action: .keystroke(key: "esc"))
            XCTFail("addRule must refuse a key an enabled collection already maps")
        } catch is CLICollectionConflictError {
            // expected
        }
        let stored = await store.loadRules()
        XCTAssertTrue(stored.isEmpty)
    }

    func testAddRuleSkipStrategyNoOpsInsteadOfThrowing() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = try await facade.addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior,
            onConflict: .skip
        )

        guard case .skipped = result else {
            return XCTFail("--on-conflict=skip must no-op on a collection-owned key, got \(result)")
        }
        let stored = await store.loadRules()
        XCTAssertTrue(stored.isEmpty)
    }

    // MARK: - The check must not over-fire

    func testAddRuleAllowsAKeyNoEnabledCollectionClaims() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = try await facade.addRule(input: "f13", action: .keystroke(key: "f14"))

        guard case .created = result else {
            return XCTFail("An unclaimed key must still be accepted, got \(result)")
        }
        let stored = await store.loadRules()
        XCTAssertEqual(stored.map(\.input), ["f13"])
    }

    func testAddRuleAllowsAKeyOwnedOnlyByADisabledCollection() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = false
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = try await facade.addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        guard case .created = result else {
            return XCTFail("A disabled collection claims nothing, got \(result)")
        }
        let stored = await store.loadRules()
        XCTAssertEqual(stored.map(\.input), ["f"])
    }

    /// A store that is already conflicted must not block an unrelated rule: only
    /// conflicts the new rule introduces are held against it.
    func testPreExistingCollectionConflictDoesNotBlockAnUnrelatedRule() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let conflicting = RuleCollection(
            id: UUID(),
            name: "Rival F Mapper",
            summary: "Also claims f on the base layer",
            category: .custom,
            mappings: [KeyMapping(input: "f", action: .keystroke(key: "x"))],
            isEnabled: true,
            isSystemDefault: false,
            icon: "square.and.pencil",
            targetLayer: .base
        )

        let (facade, store, directory) = try makeFacade(collections: [arrows, conflicting])
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertFalse(
            AdmissionEngine.mappingConflicts(in: [arrows, conflicting]).isEmpty,
            "Precondition: the collections conflict with each other"
        )

        let result = try await facade.addRule(input: "f13", action: .keystroke(key: "f14"))
        guard case .created = result else {
            return XCTFail("A pre-existing conflict must not block an unrelated key, got \(result)")
        }
        let stored = await store.loadRules()
        XCTAssertEqual(stored.map(\.input), ["f13"])
    }

    /// The facade the app and the plain CLI initialiser build has no collection
    /// loader, so its behaviour is unchanged.
    func testFacadeWithoutCollectionLoaderIsUnchanged() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kp-rule-noloader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))

        let result = try await RulesFacade(store: store).addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        guard case .created = result else {
            return XCTFail("Expected created, got \(result)")
        }
    }
}
