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
        let facade = RulesFacade(store: store, collectionLoader: { collections }, gate: ConfigurationOperationGate())
        return (facade, store, directory)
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

    private func withCommand(
        configDirectory: String, _ body: @escaping @Sendable (CLIConfigurationOperation) async throws -> Void
    ) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await CLIConfigurationOperation.run(configDirectory: configDirectory, operationGate: ConfigurationOperationGate(), preferenceDefaults: .init(defaults), body)
    }

    func testEnsureCommandReportsConflictAndLeavesNextEditUsable() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        try await fixture.collections.saveCollections([arrows])
        let file = fixture.directory.appendingPathComponent("batch.json")
        let batch = #"[{"input":"f13","output":"z"},{"input":"f","output":"f","hold":"lsft"}]"#
        try Data(batch.utf8).write(to: file)
        for args in [["f", "z"], ["f", "f", "--hold", "lsft", "--dry-run"], ["--from-file", file.path]] {
            let command = try RuleEnsure.parse(args + ["--json"])
            do {
                try await withCommand(configDirectory: fixture.directory.path) { operation in
                    try await command.run(operation: operation)
                }
                XCTFail("Expected a conflict exit code")
            } catch let exit as ExitCode {
                XCTAssertEqual(exit.rawValue, CLIExitCode.conflict.rawValue)
            }
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertTrue(saved.isEmpty)
        }
        try await withCommand(configDirectory: fixture.directory.path) { operation in
            try await operation.rules.addSimpleRemap(input: "f14", output: "x")
            let preview = try await operation.config.applyConfiguration(dryRun: true)
            XCTAssertEqual(preview.customRulesCount, 1)
        }
    }

    func testEnsureChecksPreferenceOnlyLeaderOnPreviewAndSave() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let leader = LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        let facade = RulesFacade(store: fixture.rules, collectionLoader: { [] }, leader: leader, gate: ConfigurationOperationGate())
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps([EnsureSpec(input: "tab", output: "x")], dryRun: dryRun)
                XCTFail("Tab is reserved by the leader preference")
            } catch let error as CLICollectionConflictError {
                XCTAssertEqual(error.input, "tab")
            }
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertTrue(saved.isEmpty)
        }
    }

    func testEnsureRechecksAnExistingConflictWithoutRewritingIt() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"))])
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        do {
            try await facade.addSimpleRemap(input: "f", output: "z")
            XCTFail("An old invalid mapping is not an effective assignment")
        } catch let error as CLICollectionConflictError {
            XCTAssertEqual(error.input, "f")
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testEnsureReactivatesMatchingBaseRuleWithoutLosingItsOtherLayer() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let nav = CustomRule(input: "f13", action: .keystroke(key: "x"), targetLayer: .navigation)
        let base = CustomRule(input: "f13", action: .keystroke(key: "z"), isEnabled: false, notes: "Keep")
        try await store.saveRules([nav, base])
        let change = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "z")])
        XCTAssertEqual(change, [.updated])
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.id), [nav.id, base.id])
        XCTAssertTrue(saved.allSatisfy(\.isEnabled))
        XCTAssertEqual(saved.last?.notes, "Keep")
        let shown = await facade.showRule(input: "f13")
        XCTAssertEqual(shown?.action, .keystroke(key: "z"))
        _ = try await facade.disableRule(input: "f13")
        let disabled = try await store.loadForMutation()
        XCTAssertEqual(disabled.map(\.isEnabled), [true, false])
        _ = try await facade.enableRule(input: "f13")
        let enabled = try await store.loadForMutation()
        XCTAssertTrue(enabled.allSatisfy(\.isEnabled))
        _ = try await facade.removeRemap(input: "f13")
        let remaining = try await store.loadForMutation()
        XCTAssertEqual(remaining.map(\.id), [nav.id])
    }

    func testEnsureUsesActualTapActionBeforeReactivating() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = CustomRule(
            input: "f13", action: .keystroke(key: "esc"), isEnabled: false,
            behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "tab"), holdAction: .keystroke(key: "lctl")))
        )
        try await store.saveRules([old])
        try await facade.addTapHoldRemap(input: "f13", tap: "esc", hold: "lctl")
        let saved = try await store.loadForMutation()
        guard case let .dualRole(dual) = saved.first?.behavior else { return XCTFail("Expected tap-hold") }
        XCTAssertEqual(dual.tapAction, .keystroke(key: "esc"))
        XCTAssertTrue(saved.first?.isEnabled == true)
    }

    func testEnsureCannotReplaceCustomRuleOwnedByPack() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let owned = CustomRule(title: "Pack binding", input: "f13", action: .keystroke(key: "x"), packSource: "fixture")
        try await store.saveRules([owned])
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        do {
            try await facade.addSimpleRemap(input: "f13", output: "z")
            XCTFail("A custom-rule pack also owns its keys")
        } catch let error as CLICollectionConflictError {
            XCTAssertEqual(error.collectionNames, ["Pack binding"])
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testEnsureHonorsExplicitApplyOnRetryButNeverDuringPreview() throws {
        let retry = try RuleEnsure.parse(["f13", "z", "--apply"])
        XCTAssertTrue(retry.shouldApplyOrHint(changed: false))
        let preview = try RuleEnsure.parse(["f13", "z", "--apply", "--dry-run"])
        XCTAssertFalse(preview.shouldApplyOrHint(changed: false))
        XCTAssertFalse(preview.shouldApplyOrHint(changed: true))
        let ordinary = try RuleEnsure.parse(["f13", "z"])
        XCTAssertFalse(ordinary.shouldApplyOrHint(changed: false))
    }

    func testEnsureRefusesToReadOrRewriteAnInterruptedSave() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let files = [
            "config": directory.appendingPathComponent("keypath.kbd"),
            "collections": directory.appendingPathComponent("RuleCollections.json"),
            "customRules": directory.appendingPathComponent("CustomRules.json"),
            "deviceTargetingManifest": directory.appendingPathComponent("keypath-device-targeting.manifest")
        ]
        let pendingRule = CustomRule(input: "f13", action: .keystroke(key: "x"))
        let data = try await fixture.rules.encodedRules([pendingRule])
        var contents = files.mapValues { _ in Data("[]".utf8) }
        contents["customRules"] = data
        _ = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .rules)
        let journal = RecoverableRuleWrite.journalURL(directory)
        let before = try Data(contentsOf: journal)
        for output in ["x", "z"] {
            for dryRun in [true, false] {
                do {
                    try await withCommand(configDirectory: directory.path) { operation in
                        _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: output)], dryRun: dryRun)
                    }
                    XCTFail("Do not report success against uncommitted rules")
                } catch {
                    XCTAssertTrue(error.localizedDescription.contains("recovery"))
                }
                XCTAssertEqual(try Data(contentsOf: journal), before)
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files["customRules"])), data)
            }
        }
    }

    func testEnableCannotIntroduceAPackConflict() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let nav = CustomRule(input: "f", action: .keystroke(key: "x"), targetLayer: .navigation)
        let base = CustomRule(input: "f", action: .keystroke(key: "z"), isEnabled: false)
        try await store.saveRules([nav, base])
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        do {
            _ = try await facade.enableRule(input: "f")
            XCTFail("The base key belongs to an enabled pack")
        } catch let error as CLICollectionConflictError {
            XCTAssertEqual(error.input, "f")
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
        var invalid = base
        invalid.isEnabled = true
        try await store.saveRules([nav, invalid])
        let original = try Data(contentsOf: file)
        do {
            _ = try await facade.enableRule(input: "f")
            XCTFail("An enabled but unusable rule is still a conflict")
        } catch is CLICollectionConflictError {}
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testActiveLeaderCannotBeClaimedByAChord() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let path = SequenceDefinition(name: "Next", keys: ["n", "p"], action: .perform(.keystroke(key: "right")))
        let paths = RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity,
            mappings: [], isEnabled: true, configuration: .sequences(.init(sequences: [path]))
        )
        let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        let facade = RulesFacade(store: fixture.rules, collectionLoader: { [paths] }, leader: leader, gate: ConfigurationOperationGate())
        let chord = EnsureSpec(input: "space f", output: "z")
        for specs in [[chord], [EnsureSpec(input: "f13", output: "z"), chord]] {
            for dryRun in [true, false] {
                do {
                    _ = try await facade.ensureRemaps(specs, dryRun: dryRun)
                    XCTFail("A chord must not intercept the Leader")
                } catch let error as CLICollectionConflictError {
                    XCTAssertEqual(error.input, chord.input)
                }
                let saved = try await fixture.rules.loadForMutation()
                XCTAssertTrue(saved.isEmpty)
            }
        }
        try await facade.addSimpleRemap(input: "a b", output: "z")
    }

    func testSpacedKeyNameUpdatesOneAssignment() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await facade.addSimpleRemap(input: "lsft", output: "x")
        let replaced = try await facade.addSimpleRemap(input: "left shift", output: "z")
        XCTAssertTrue(replaced)
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.action), [.keystroke(key: "z")])
        XCTAssertFalse(KanataKeyConverter.isSameKey("a b", "b a"))
    }

    func testReplaceSpacedAliasPreservesOtherLayersAndPackRules() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let nav = CustomRule(input: "left shift", action: .keystroke(key: "x"), targetLayer: .navigation)
        try await store.saveRules([nav])
        _ = try await facade.addRule(input: "lsft", action: .keystroke(key: "z"), onConflict: .replace)
        let first = try await store.loadForMutation()
        XCTAssertEqual(first.map(\.targetLayer), [.navigation, .base])
        let pack = CustomRule(input: "left shift", action: .keystroke(key: "x"), packSource: "fixture")
        try await store.saveRules([pack])
        do {
            _ = try await facade.addRule(input: "lsft", action: .keystroke(key: "z"), onConflict: .replace)
            XCTFail("A pack binding cannot be replaced with an alias")
        } catch is CLICollectionConflictError {}
        let final = try await store.loadForMutation()
        XCTAssertEqual(final.map(\.id), [pack.id])
    }

    func testReplaceCustomLayerAfterPersistenceNormalizesItsName() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await facade.addRule(input: "f13", action: .keystroke(key: "x"), targetLayer: "Work")
        _ = try await facade.addRule(input: "f13", action: .keystroke(key: "z"), targetLayer: "Work", onConflict: .replace)
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.targetLayer), [.custom("work")])
        XCTAssertEqual(saved.map(\.action), [.keystroke(key: "z")])
    }

    func testReactivatingMatchingRulePreservesUnspecifiedOverrides() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let rule = CustomRule(
            input: "f13", action: .keystroke(key: "z"), shiftedOutput: "x", isEnabled: false,
            deviceOverrides: [DeviceKeyOverride(deviceHash: "0x1234", output: .keystroke(key: "y"))]
        )
        try await store.saveRules([rule])
        try await facade.addSimpleRemap(input: "f13", output: "z")
        let saved = try await store.loadForMutation()
        let restored = try XCTUnwrap(saved.first)
        XCTAssertTrue(restored.isEnabled)
        XCTAssertEqual(restored.shiftedOutput, rule.shiftedOutput)
        XCTAssertEqual(restored.deviceOverrides, rule.deviceOverrides)
    }

    func testUnchangedApplyRetriesReloadAndReportsFailure() async throws {
        actor Reloads {
            var count = 0
            func reload() -> Bool {
                count += 1
                return count > 1
            }
        }
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let reloads = Reloads()
        let command = try RuleEnsure.parse(["f13", "z", "--apply", "--quiet"])
        let directory = fixture.directory
        try await withCommand(configDirectory: directory.path) { operation in
            let config = ConfigFacade(operation: operation, reloadHandler: { await reloads.reload() })
            try await operation.rules.addSimpleRemap(input: "f13", output: "z")
            do {
                try await command.run(operation: operation, config: config)
                XCTFail("An unchanged assignment still needs a successful reload")
            } catch let exit as ExitCode {
                XCTAssertEqual(exit.rawValue, CLIExitCode.serviceUnreachable.rawValue)
            }
            try await command.run(operation: operation, config: config)
        }
        let calls = await reloads.count
        XCTAssertEqual(calls, 2)
    }

    func testEnsureRejectsTapHoldChordsInPreviewAndBatch() async throws {
        let (facade, _, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let specs = [EnsureSpec(input: "f13", output: "x"), EnsureSpec(input: "a b", output: "z", hold: "lsft")]
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps(specs, dryRun: dryRun)
                XCTFail("A chord cannot have a hold action")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("chord"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
        }
    }

    func testEnsureUsesThePersistedMinimumTapTimeoutOnRetry() async throws {
        let (facade, _, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let spec = EnsureSpec(input: "f13", output: "x", hold: "lsft", timeout: 0)
        _ = try await facade.ensureRemaps([spec])
        let retry = try await facade.ensureRemaps([spec])
        XCTAssertEqual(retry, [.unchanged])
    }

    func testInvalidEnsureEntriesNeverSaveEarlierEntries() async throws {
        let (facade, _, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let valid = EnsureSpec(input: "f13", output: "x")
        let invalid = [
            EnsureSpec(input: "f14", output: "C-C-a"),
            EnsureSpec(input: "f14", output: "z", hold: "RA-AG-a"),
            EnsureSpec(input: "f14", output: "z", hold: "lsft", timeout: 65536),
            EnsureSpec(input: "", output: "z"),
            EnsureSpec(input: "badkeyname", output: "x"),
            EnsureSpec(input: "a badkeyname", output: "x"),
            EnsureSpec(input: "f14", output: "badkeyname"),
            EnsureSpec(input: "f14", output: "z", hold: "badkeyname")
        ]
        for spec in invalid {
            for dryRun in [true, false] {
                do {
                    _ = try await facade.ensureRemaps([valid, spec], dryRun: dryRun)
                    XCTFail("Expected validation to fail")
                } catch is EnsureValidationError {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
            }
        }
    }

    func testGeneratedTapHoldUsesTypedAliasesAndLargestTimeout() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await withCommand(configDirectory: fixture.directory.path) { operation in
            let specs = [
                EnsureSpec(input: "f13", output: "esc", hold: "left shift", timeout: 65535),
                EnsureSpec(input: "f14", output: "tab", hold: "hyper"),
                EnsureSpec(input: "f15", output: "ret", hold: "meh")
            ]
            _ = try await operation.rules.ensureRemaps(specs)
            let repeated = try await operation.rules.ensureRemaps(specs)
            XCTAssertEqual(repeated, [.unchanged, .unchanged, .unchanged])
            let preview = try await operation.config.applyConfiguration(dryRun: true)
            XCTAssertEqual(preview.customRulesCount, 3)
        }
        let rules = try await fixture.rules.loadForMutation()
        let holds = rules.compactMap { rule -> KeyAction? in
            guard case let .dualRole(dual) = rule.behavior else { return nil }
            return dual.holdAction
        }
        XCTAssertEqual(holds, [.keystroke(key: "lsft"), .hyper, .meh])
    }

    func testEnsureEquivalentAliasesKeepExistingOverrides() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        for enabled in [true, false] {
            let old = CustomRule(
                input: "f13", action: .keystroke(key: "escape"), shiftedOutput: "x", isEnabled: enabled, notes: "Keep",
                deviceOverrides: [DeviceKeyOverride(deviceHash: "0x1234", output: .keystroke(key: "y"))]
            )
            try await store.saveRules([old])
            try await facade.addSimpleRemap(input: "f13", output: "esc")
            let saved = try await store.loadForMutation()
            let rule = try XCTUnwrap(saved.first)
            XCTAssertEqual(rule.id, old.id)
            XCTAssertTrue(rule.isEnabled)
            XCTAssertEqual(rule.action, .keystroke(key: "esc"))
            XCTAssertEqual(rule.shiftedOutput, old.shiftedOutput)
            XCTAssertEqual(rule.notes, old.notes)
            XCTAssertEqual(rule.deviceOverrides, old.deviceOverrides)
            let retry = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "escape")])
            XCTAssertEqual(retry, [.unchanged])
        }
    }

    func testEnsureRejectsShortcutRewrittenOnReload() async throws {
        try await checkUnsafeUpdate(
            CustomRule(input: "f13", action: .keystroke(key: "x"), notes: "Copy [base layer]"),
            EnsureSpec(input: "f13", output: "C-c")
        )
    }

    func testEnsureRejectsHoldThatWouldHideShiftFork() async throws {
        try await checkUnsafeUpdate(
            CustomRule(input: "f13", action: .keystroke(key: "x"), shiftedOutput: "y"),
            EnsureSpec(input: "f13", output: "z", hold: "lsft")
        )
    }

    private func checkUnsafeUpdate(_ rule: CustomRule, _ spec: EnsureSpec) async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([rule])
        let url = directory.appendingPathComponent("CustomRules.json")
        let bytes = try Data(contentsOf: url)
        let before = KanataConfiguration.generateFromCollections([rule].asRuleCollections())
        if rule.shiftedOutput != nil { XCTAssertTrue(before.contains("(fork ")) }
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps([spec], dryRun: dryRun)
                XCTFail("Unsafe update accepted")
            } catch is EnsureValidationError {}
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            let saved = try await store.loadForMutation()
            XCTAssertEqual(saved.first?.action, rule.action)
            XCTAssertTrue(KanataConfiguration.generateFromCollections(saved.asRuleCollections()) == before)
        }
    }

    func testEnsureRejectsKeysRenderedAsText() async throws {
        for key in ["quot", "kppl"] {
            let rule = CustomRule(input: "f13", action: .keystroke(key: key))
            XCTAssertTrue(KanataConfiguration.generateFromCollections([rule].asRuleCollections()).contains("(macro "))
            try await checkUnsafeUpdate(CustomRule(input: "f13", action: .keystroke(key: "x")),
                                        EnsureSpec(input: "f13", output: key))
        }
    }

    func testEnsureUpdatesOppositeHandTiming() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let tap = KeyAction.keystroke(key: "x")
        var dual = DualRoleBehavior(tapAction: tap, holdAction: .keystroke(key: "lsft"))
        dual.useOppositeHand = true
        try await store.saveRules([CustomRule(input: "f13", action: tap, behavior: .dualRole(dual))])
        _ = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "x", hold: "lsft", timeout: 315)], dryRun: false)
        let saved = try await store.loadForMutation()
        XCTAssertTrue(KanataConfiguration.generateFromCollections(saved.asRuleCollections()).contains("(tap-hold-opposite-hand 315 "))
    }

    func testEnsureMixedCaseModifiers() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let single = EnsureSpec(input: "f13", output: "m-right")
        let batch = [single, EnsureSpec(input: "f14", output: "c-S-a")]
        for specs in [[single], batch] {
            let preview = try await facade.ensureRemaps(specs, dryRun: true)
            let actual = try await facade.ensureRemaps(specs)
            XCTAssertEqual(preview, actual)
            let saved = try await store.loadForMutation()
            XCTAssertEqual(saved.first?.action, .keystroke(key: "M-right"))
            if specs.count == 2 { XCTAssertEqual(saved.last?.action, .keystroke(key: "C-S-a")) }
        }
    }

    func testEnsureRefusesDuplicateIDs() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        try await store.saveRules(["f13", "f14"].map { CustomRule(id: id, input: $0, action: .keystroke(key: "x")) })
        let before = try await store.loadForMutation()
        do {
            _ = try await facade.ensureRemaps([EnsureSpec(input: "f14", output: "y")])
            XCTFail("Accepted ambiguous rule IDs")
        } catch is EnsureValidationError {}
        let after = try await store.loadForMutation()
        XCTAssertEqual(after, before)
    }

    func testEnsureRightModifiersAndAlt() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        for prefix in ["RA", "RC", "RM", "RS", "AG"] {
            let key = prefix + "-x"
            _ = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: key)])
            let saved = try await store.loadForMutation()
            XCTAssertTrue(KanataConfiguration.generateFromCollections(saved.asRuleCollections()).contains(key), key)
        }
        _ = try await facade.ensureRemaps([EnsureSpec(input: "f14", output: "esc", hold: "alt")])
        let saved = try await store.loadForMutation()
        XCTAssertTrue(KanataConfiguration.generateFromCollections(saved.asRuleCollections()).contains("esc lalt"))
    }

    func testEnsureValidatesAppInclude() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let apps = [AppKeymap(bundleIdentifier: "test.app", displayName: "Test App",
                              overrides: [AppKeyOverride(inputKey: "a", action: .keystroke(key: "b"))])]
        let store = AppKeymapStore(fileURL: fixture.directory.appendingPathComponent("AppKeymaps.json"))
        try await store.saveKeymaps(apps)
        let include = fixture.directory.appendingPathComponent("keypath-apps.kbd")
        let content = AppConfigGenerator.generate(from: apps)
        try content.write(to: include, atomically: true, encoding: .utf8)
        for args in [["--dry-run"], [], []] {
            let conflict = try RuleEnsure.parse(["a", "x", "--json"] + args)
            do {
                try await withCommand(configDirectory: fixture.directory.path) { operation in
                    try await conflict.run(operation: operation)
                }
                XCTFail("App-specific alias would hide the mapping")
            } catch let exit as ExitCode {
                XCTAssertEqual(exit.rawValue, CLIExitCode.conflict.rawValue)
            }
            let rules = try await fixture.rules.loadForMutation()
            XCTAssertFalse(rules.contains { $0.input == "a" })
            let command = try RuleEnsure.parse(["f13", "x", "--json"] + args)
            try await withCommand(configDirectory: fixture.directory.path) { operation in
                try await command.run(operation: operation)
            }
            XCTAssertEqual(try String(contentsOf: include, encoding: .utf8), content)
        }
    }

    func testEnsureRejectsStructuredActionsInShiftForks() async throws {
        for output in ["hyper", "meh"] {
            try await checkUnsafeUpdate(
                CustomRule(input: "f13", action: .keystroke(key: "x"), shiftedOutput: "y"),
                EnsureSpec(input: "f13", output: output)
            )
        }
    }

    func testEnsureMediaAliases() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let specs = [EnsureSpec(input: "f13", output: "voldwn"), EnsureSpec(input: "f14", output: "brdown")]
        _ = try await facade.ensureRemaps(specs)
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.action), [.keystroke(key: "vold"), .keystroke(key: "brdn")])
    }

    func testGroupChordConflictRefusesEntireBatch() async throws {
        var group = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.chordGroups })
        group.isEnabled = true
        group.configuration = .chordGroups(.benVallackPreset)
        let (facade, store, directory) = try makeFacade(collections: [group])
        defer { try? FileManager.default.removeItem(at: directory) }
        let batch = [EnsureSpec(input: "f13", output: "z"), EnsureSpec(input: "s d", output: "x")]
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps(batch, dryRun: dryRun)
                XCTFail("The chord group owns S+D")
            } catch is CLICollectionConflictError {}
            let saved = try await store.loadForMutation()
            XCTAssertTrue(saved.isEmpty)
        }
    }

    func testEnableRejectsPunctuationAliasConflict() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(input: "eql", action: .keystroke(key: "x")),
                                   CustomRule(input: "=", action: .keystroke(key: "y"), isEnabled: false)])
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps([EnsureSpec(input: "=", output: "z")], dryRun: dryRun)
                XCTFail("Ensure must not overwrite the other alias")
            } catch is CLICollectionConflictError {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        do {
            _ = try await facade.enableRule(input: "=")
            XCTFail("Two aliases cannot own the same key")
        } catch is CLICollectionConflictError {}
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testOrdinaryTimeoutControlsTapRepressWindow() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "x", hold: "lsft", timeout: 315)])
        let saved = try await store.loadForMutation()
        XCTAssertTrue(KanataConfiguration.generateFromCollections(saved.asRuleCollections()).contains("(tap-hold 315 $hold-timeout x lsft)"))
    }

    func testEnsureRejectsModifiedSequenceSource() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("keypath.kbd")
        let source = ";; Generated by KeyPath\n;; Enabled: none\n(defsrc f13)(deflayer base sldr)\n(defvirtualkeys personal f3)\n(defseq personal (b c))"
        try source.write(to: file, atomically: true, encoding: .utf8)
        for args in [["--dry-run"], []] {
            let command = try RuleEnsure.parse(["f13", "x", "--json"] + args)
            do {
                try await withCommand(configDirectory: fixture.directory.path) { operation in
                    try await command.run(operation: operation)
                }
                XCTFail("The managed prefix has been edited")
            } catch let exit as ExitCode {
                XCTAssertEqual(exit.rawValue, CLIExitCode.validation.rawValue)
            }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertTrue(saved.isEmpty)
        }
    }

    func testEnableRefusesLegacyHoldOnChord() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = tapHoldF()
        try await store.saveRules([CustomRule(input: "s d", action: hold.action, isEnabled: false, behavior: hold.behavior)])
        do {
            _ = try await facade.enableRule(input: "s d")
            XCTFail("Chord generation drops the hold behavior")
        } catch is EnsureValidationError {}
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.first?.isEnabled, false)
    }

    func testApplyRecoversInterruptedAppKeymapsBeforeEnsure() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let dir = fixture.directory
        let files = ["config": dir.appendingPathComponent("keypath.kbd"), "appKeymaps": dir.appendingPathComponent("AppKeymaps.json"),
                     "appInclude": dir.appendingPathComponent("keypath-apps.kbd"), "deviceTargetingManifest": dir.appendingPathComponent("keypath-device-targeting.manifest")]
        _ = try RecoverableRuleWrite.stage(files: files, contents: files.mapValues { _ in Data("[]".utf8) }, directory: dir, scope: .appKeymaps)
        try await withCommand(configDirectory: dir.path) { operation in
            let config = ConfigFacade(operation: operation, reloadHandler: { true })
            _ = try await config.applyConfiguration()
            try RulesFacade.requireCommittedRules(in: dir)
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
        }
    }

    func testEnsureRefusesShiftedChord() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let rule = CustomRule(input: "s d", action: .keystroke(key: "x"), shiftedOutput: "y", isEnabled: false)
        try await store.saveRules([rule])
        let saved = try await store.loadForMutation()
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "a"), EnsureSpec(input: "s d", output: "z")], dryRun: dryRun)
                XCTFail("A chord cannot render a Shift override")
            } catch is EnsureValidationError {}
            let after = try await store.loadForMutation()
            XCTAssertEqual(after, saved)
        }
    }

    func testEnsureDoesNotOverwriteExternalEditDuringValidation() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await facade.ensureRemaps([EnsureSpec(input: "f13", output: "z")]) { _ in
                try await store.saveRules([CustomRule(input: "f14", action: .keystroke(key: "x"))])
            }
            XCTFail("Expected an external edit to abort the save")
        } catch is EnsureValidationError {}
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.input), ["f14"])
    }

    func testEnsureChecksRevisionEvenOnRetry() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let spec = EnsureSpec(input: "f13", output: "z")
        _ = try await facade.ensureRemaps([spec])
        do {
            _ = try await facade.ensureRemaps([spec]) { _ in try await store.saveRules([]) }
            XCTFail("The rule no longer exists")
        } catch is EnsureValidationError {}
    }

    func testChordCannotHideDeviceOverride() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let device = DeviceKeyOverride(deviceHash: "0x1234", output: .keystroke(key: "y"))
        let rule = CustomRule(input: "s d", action: .keystroke(key: "x"), isEnabled: false, deviceOverrides: [device])
        try await store.saveRules([rule])
        do {
            _ = try await facade.enableRule(input: "s d")
            XCTFail("Chord cannot render a device override")
        } catch is EnsureValidationError {}
        do {
            _ = try await facade.ensureRemaps([EnsureSpec(input: "s d", output: "z")])
            XCTFail("Chord cannot render a device override")
        } catch is EnsureValidationError {}
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.first?.isEnabled, false)
    }

    func testApplyRetryPreservesHandwrittenKeyboard() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("keypath.kbd")
        let source = "(defsrc f13)(deflayer base x)"
        try source.write(to: file, atomically: true, encoding: .utf8)
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "z"))])
        let command = try RuleEnsure.parse(["f13", "z", "--apply", "--quiet"])
        try await withCommand(configDirectory: fixture.directory.path) { operation in
            let config = ConfigFacade(operation: operation, reloadHandler: { true })
            do {
                try await command.run(operation: operation, config: config)
                XCTFail("Retry overwrote the handwritten mapping")
            } catch let exit as ExitCode {
                XCTAssertEqual(exit.rawValue, CLIExitCode.validation.rawValue)
            }
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
    }

    func testEnsureRechecksAppOwnershipAfterValidation() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json"))
        do {
            _ = try await facade.ensureRemaps([EnsureSpec(input: "a", output: "x")]) { _ in
                try await apps.saveKeymaps([AppKeymap(bundleIdentifier: "test.app", displayName: "Test App",
                                                      overrides: [AppKeyOverride(inputKey: "a", action: .keystroke(key: "b"))])])
            }
            XCTFail("Competing owner appeared during validation")
        } catch is EnsureValidationError {}
        let saved = try await store.loadForMutation()
        XCTAssertTrue(saved.isEmpty)
    }

    func testLegacyManagedEditsCanAccumulateBeforeApply() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await withCommand(configDirectory: directory.path) { operation in
            let config = ConfigFacade(operation: operation, reloadHandler: { true })
            _ = try await config.applyConfiguration()
        }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        if FileManager.default.fileExists(atPath: fingerprint.path) { try FileManager.default.removeItem(at: fingerprint) }
        for args in [["f13", "x", "--dry-run"], ["f13", "x"], ["f14", "y"], ["f14", "y", "--apply"]] {
            let command = try RuleEnsure.parse(args + ["--quiet"])
            try await withCommand(configDirectory: directory.path) { operation in
                try await command.run(operation: operation, config: ConfigFacade(operation: operation, reloadHandler: { true }))
            }
            if args.contains("--dry-run") { XCTAssertFalse(FileManager.default.fileExists(atPath: fingerprint.path)) }
        }
        let saved = try await fixture.rules.loadForMutation()
        XCTAssertEqual(saved.map(\.input), ["f13", "f14"])
    }

    func testValidatedApplyCannotReplaceInterveningEdit() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("keypath.kbd")
        let source = "(defsrc f13)(deflayer base x)"
        try await withCommand(configDirectory: fixture.directory.path) { operation in
            let config = ConfigFacade(operation: operation, reloadHandler: { true })
            try await config.validateCandidate([])
            try source.write(to: file, atomically: true, encoding: .utf8)
            do {
                _ = try await config.applyConfiguration()
                XCTFail("Overwrote intervening change")
            } catch is KeyPathError {}
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
    }

    func testSimpleEnsureRefusesPackKeyBeforeWriting() async throws {
        try await checkEnsureConflict(hold: false)
    }

    func testTapHoldEnsureRefusesPackKeyBeforeWriting() async throws {
        try await checkEnsureConflict(hold: true)
    }

    private func checkEnsureConflict(hold: Bool) async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await facade.addSimpleRemap(input: "f13", output: "z")
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        do {
            if hold {
                try await facade.addTapHoldRemap(input: "f", tap: "f", hold: "lsft")
            } else {
                try await facade.addSimpleRemap(input: "f", output: "z")
            }
            XCTFail("An enabled pack owns F")
        } catch let error as CLICollectionConflictError {
            XCTAssertEqual(error.collectionNames, ["Home Row Arrows"])
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
        try await facade.addSimpleRemap(input: "f14", output: "x")
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.input), ["f13", "f14"])
    }

    func testEnsureConflictRefusesWholeBatchIncludingPreview() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, _, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let specs = [EnsureSpec(input: "f13", output: "x"), EnsureSpec(input: "f", output: "z")]
        for dryRun in [true, false] {
            do {
                _ = try await facade.ensureRemaps(specs, dryRun: dryRun)
                XCTFail("The second entry conflicts")
            } catch let error as CLICollectionConflictError {
                XCTAssertEqual(error.input, "f")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
        }
    }

    func testEnsurePreviewAndSaveSeeEarlierBatchEntries() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = EnsureSpec(input: "f13", output: "x")
        let last = EnsureSpec(input: "f13", output: "z", hold: "lsft")
        let batch = [first, last, last]
        let preview = try await facade.ensureRemaps(batch, dryRun: true)
        XCTAssertEqual(preview, [.created, .updated, .unchanged])
        let empty = try await store.loadForMutation()
        XCTAssertTrue(empty.isEmpty)
        let changes = try await facade.ensureRemaps(batch)
        XCTAssertEqual(changes, preview)
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        let retried = try await facade.ensureRemaps(batch)
        XCTAssertEqual(retried, [.unchanged, .unchanged, .unchanged])
        let extra = EnsureSpec(input: "f14", output: "z")
        let mixed = try await facade.ensureRemaps(batch + [extra], dryRun: true)
        XCTAssertEqual(mixed, retried + [.created])
        let repeated = try await facade.ensureRemaps([last])
        XCTAssertEqual(repeated, [.unchanged])
        XCTAssertEqual(try Data(contentsOf: file), before)
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.action), [.keystroke(key: "z")])
    }

    func testEnsurePreservesUnreadableCustomRules() async throws {
        let (facade, _, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("CustomRules.json")
        let invalid = Data("broken".utf8)
        try invalid.write(to: file)
        do {
            try await facade.addSimpleRemap(input: "f13", output: "z")
            XCTFail("An unreadable file must block edits")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: file), invalid)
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

        let result = try await RulesFacade(store: store, gate: ConfigurationOperationGate()).addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        guard case .created = result else {
            return XCTFail("Expected created, got \(result)")
        }
    }
}
