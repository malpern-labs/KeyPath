import ArgumentParser
@testable import KeyPathAppKit
@testable import KeyPathCLI
import KeyPathCore
import KeyPathRulesCore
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
        let facade = RulesFacade(store: store, isolatedGate: ConfigurationOperationGate(), collectionLoader: { collections })
        return (facade, store, directory)
    }

    func testEnsureReadsAdjacentCollections() async throws {
        let (_, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        try await RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")).saveCollections([arrows])
        let facade = RulesFacade(store: store, isolatedGate: ConfigurationOperationGate())
        do {
            _ = try await facade.addSimpleRemap(input: "f", output: "z")
            XCTFail("Missing collection check")
        } catch let failure as CLICollectionConflictError {
            XCTAssertEqual(failure.input, "f")
        }
        let saved = await store.loadRules()
        XCTAssertTrue(saved.isEmpty)
    }

    func testEnsureRejectsChordOnSequenceLeader() async throws {
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("space")
        let path = SequenceDefinition(name: "Next", keys: ["n", "p"], action: .perform(.keystroke(key: "right")))
        let paths = RuleCollection(id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity,
                                   mappings: [], isEnabled: true, configuration: .sequences(.init(sequences: [path])))
        let (facade, store, directory) = try makeFacade(collections: [leader, paths])
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await facade.addSimpleRemap(input: "space j", output: "x")
            XCTFail("Chord intercepts the sequence leader")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("chord"))
        }
        let saved = await store.loadRules()
        XCTAssertTrue(saved.isEmpty)
        _ = try await facade.addSimpleRemap(input: "k", output: "x")
    }

    func testEnsureRefusesEnabledActivatorBeforeWriting() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        for dual in [false, true] {
            let (facade, store, directory) = try makeFacade(collections: [arrows])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = await store.persistenceURL
            do {
                if dual {
                    _ = try await facade.addTapHoldRemap(input: "f", tap: "f", hold: "lsft")
                } else {
                    _ = try await facade.addSimpleRemap(input: "f", output: "z")
                }
                XCTFail("Ensure accepted an input claimed by Home Row Arrows")
            } catch let failure as CLICollectionConflictError {
                XCTAssertEqual(failure.input, "f")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            _ = try await facade.addSimpleRemap(input: "f14", output: "a")
            let saved = await store.loadRules()
            XCTAssertEqual(saved.map(\.input), ["f14"])
        }
    }

    func testEnsureBatchRefusalIsIdenticalInPreviewAndSave() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let saved = CustomRule(input: "f14", action: .keystroke(key: "x"), notes: "Keep me")
        try await store.saveRules([saved])
        let before = try Data(contentsOf: file)
        let edit = try JSONDecoder().decode(EnsureSpec.self, from: Data(#"{"input":"f14","output":"a"}"#.utf8))
        XCTAssertEqual(edit.timeout, 200)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([edit, .init(input: "F", output: "f", hold: "lsft")], dryRun: preview)
                XCTFail("The second row must refuse the whole batch")
            } catch let conflict as CLICollectionConflictError {
                XCTAssertTrue(conflict.collectionNames.contains("Home Row Arrows"))
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        let predicted = try await facade.ensureRules([edit, edit], dryRun: true)
        XCTAssertEqual(predicted, [.updated, .unchanged])
        XCTAssertEqual(try Data(contentsOf: file), before)
        let result = try await facade.ensureRules([edit, edit], dryRun: false)
        XCTAssertEqual(predicted, result)
        let rules = try await store.loadForMutation()
        XCTAssertEqual(rules.map(\.id), [saved.id])
        XCTAssertEqual(rules.first?.notes, saved.notes)
        XCTAssertEqual(rules.first?.action, .keystroke(key: "a"))
    }

    func testEnsureLeavesUnreadableRulesUntouched() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let bytes = Data("{".utf8)
        try bytes.write(to: file)
        do {
            _ = try await facade.addSimpleRemap(input: "f14", output: "a")
            XCTFail("Malformed source was treated as an empty rule list")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testEnsurePreservesAdvancedHoldSettings() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        var hold = DualRoleBehavior(tapAction: .keystroke(key: "f"), holdAction: .keystroke(key: "lsft"))
        hold.activateHoldOnOtherKey = true
        let rule = CustomRule(input: "f", action: .keystroke(key: "f"), behavior: .dualRole(hold))
        try await store.saveRules([rule])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        let result = try await facade.ensureRules([.init(input: "f", output: "f", hold: "lsft")], dryRun: false)
        XCTAssertEqual(result, [.unchanged])
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testEnsureRechecksExistingRuleAndSelectedLeader() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("tab")
        let (facade, store, directory) = try makeFacade(collections: [arrows, leader])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(title: "Named", input: "f", action: .keystroke(key: "z"))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for (key, out) in [("f", "z"), ("f", "x"), ("tab", "esc")] {
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: key, output: out)], dryRun: preview)
                    XCTFail("Accepted competing owner for \(key) → \(out)")
                } catch let conflict as CLICollectionConflictError { XCTAssertEqual(conflict.input, key) }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testEnsureNeverClaimsAnActionThatChangesWhenReopened() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(input: "f14", action: .keystroke(key: "M-c"), notes: "Copy [base layer]")])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "f14", output: "C-c")], dryRun: preview)
                XCTFail("A legacy shortcut migration would change this action")
            } catch is CLIConflictError {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureUsesSameMinimumTimeoutOnCreateAndUpdate() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let edit = EnsureSpec(input: "f14", output: "a", hold: "lsft", timeout: 0)
        let results = try await facade.ensureRules([edit, edit], dryRun: false)
        XCTAssertEqual(results, [.created, .unchanged])
        let saved = try await store.loadForMutation()
        guard case let .dualRole(dual) = saved.first?.behavior else { return XCTFail("Missing dual role") }
        XCTAssertEqual(dual.tapTimeout, 1)
    }

    func testEnsureRejectsInvalidSecondRowAndDeviceOverrides() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let overrides = [DeviceKeyOverride(deviceHash: "0xABCD1234", output: .keystroke(key: "x"), behavior: nil)]
        var rule = CustomRule(input: "f14", action: .keystroke(key: "a"), deviceOverrides: overrides)
        rule.isEnabled = false
        try await store.saveRules([rule])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        let invalid = [EnsureSpec(input: "f14", output: "esc"), .init(input: "a", output: ""),
                       .init(input: " ", output: "x"), .init(input: "b", output: "b", hold: " "),
                       .init(input: "c", output: "not-a-key"),
                       .init(input: "a", output: "RA-x"), .init(input: "(", output: "a", hold: "lsft"), .init(input: "alt", output: "a"),
                       .init(input: "backtick", output: "esc"), .init(input: "a", output: "C-C-a"),
                       .init(input: "a", output: "a", hold: "AG-RA-x"), .init(input: "🦊", output: "a"),
                       .init(input: "b", output: "🦊"), .init(input: "b", output: "a", hold: "lsft", timeout: 65536),
                       .init(input: "f13", output: "a", hold: "lsft", timeout: 65536)]
        for preview in [true, false] {
            for row in invalid {
                do {
                    _ = try await facade.ensureRules([.init(input: "f13", output: "x"), row], dryRun: preview)
                    XCTFail("Unexpected success for \(row)")
                } catch is CLIConflictError {
                    XCTAssertEqual(row.input, "f14")
                } catch let error as KeyPathError {
                    guard case .configuration(.validationFailed) = error else { throw error }
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testEnsureRejectsOppositeHandTimeout() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        var dual = DualRoleBehavior(tapAction: .keystroke(key: "f"), holdAction: .keystroke(key: "lsft"))
        dual.useOppositeHand = true
        try await store.saveRules([CustomRule(input: "f", action: .keystroke(key: "f"), behavior: .dualRole(dual))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "f", output: "f", hold: "lsft", timeout: 300)], dryRun: preview)
                XCTFail("No tap timeout in opposite-hand mode")
            } catch let error as KeyPathError {
                guard case .configuration(.validationFailed) = error else { throw error }
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureCanonicalAliasReopens() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        for preview in [true, false] {
            let result = try await facade.ensureRules([.init(input: "rightalt", output: "esc")], dryRun: preview)
            XCTAssertEqual(result, [.created])
        }
        let reopened = try await CustomRulesStore(fileURL: file).loadForMutation()
        XCTAssertTrue(reopened.contains { $0.isForKey("ralt") && $0.action == .keystroke(key: "esc") })
    }

    func testEnsureChecksEmissionAndRendersSpacedAliases() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let edit = EnsureSpec(input: "f14", output: "left shift")
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for preview in [true, false] {
                for bad in [EnsureSpec(input: "a", output: "f21"), .init(input: "a", output: "a", hold: "f21")] {
                    do {
                        _ = try await facade.ensureRules([edit, bad], dryRun: preview)
                        XCTFail("Session cannot emit F21")
                    } catch let error as KeyPathError {
                        guard case .configuration(.validationFailed) = error else { throw error }
                    }
                    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                }
            }
            _ = try await facade.ensureRules([edit, .init(input: "f15", output: "page up")], dryRun: false)
            let rules = try await CustomRulesStore(fileURL: file).loadForMutation()
            let config = KanataConfiguration.generateFromCollections(rules.asRuleCollections())
            XCTAssertEqual(rules.first?.action, .keystroke(key: "lsft"))
            XCTAssertTrue(config.contains("lsft"))
            XCTAssertEqual(rules.last?.action, .keystroke(key: "pgup"))
            XCTAssertFalse(config.contains("(macro page up)"))
            _ = try await facade.addSimpleRemap(input: "f16", output: "C-apostrophe")
            let updated = try await CustomRulesStore(fileURL: file).loadForMutation()
            XCTAssertEqual(updated.last?.action, .keystroke(key: "C-'"))
            XCTAssertTrue(KanataConfiguration.generateFromCollections(updated.asRuleCollections()).contains("C-'"))
            XCTAssertFalse(config.contains("(macro left shift)"))
        }
    }

    func testEnsureRejectsLayerAndPhysicalAliasAmbiguity() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        var nav = CustomRule(input: "f14", action: .keystroke(key: "x"))
        nav.targetLayer = .navigation
        var left = CustomRule(input: "lsft", action: .keystroke(key: "a"), deviceOverrides: [DeviceKeyOverride(deviceHash: "0xABCD1234", output: .keystroke(key: "x"), behavior: nil)])
        left.isEnabled = false
        let right = CustomRule(input: "rsft", action: .keystroke(key: "x"), targetLayer: .navigation)
        try await store.saveRules([nav, left, right])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for preview in [true, false] {
                let batches: [[EnsureSpec]] = [[.init(input: "alt", output: "a"), .init(input: "lalt", output: "b")], [.init(input: "f14", output: "a")], [.init(input: "left shift", output: "esc")],
                                               [.init(input: "right shift", output: "esc")], [.init(input: "bspc", output: "a"), .init(input: "⌫", output: "b")], [
                                                   .init(input: "bspc", output: "a"),
                                                   .init(input: "bks", output: "b")
                                               ]]
                for rows in batches {
                    do {
                        _ = try await facade.ensureRules(rows, dryRun: preview)
                        XCTFail("Ambiguous edit")
                    } catch is CLIConflictError {
                    } catch let error as KeyPathError {
                        guard case .configuration(.validationFailed) = error else { throw error }
                    }
                    XCTAssertEqual(try Data(contentsOf: file), before)
                }
            }
        }
    }

    func testEnsureRejectsLegacyAliasAndRepeatedChord() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        for row in [EnsureSpec(input: "f f", output: "z"), .init(input: "lalt", output: "y")] {
            try await store.saveRules(row.input == "lalt" ? [CustomRule(input: "alt", action: .keystroke(key: "x"))] : [])
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([row], dryRun: preview)
                    XCTFail("Uncertain input accepted")
                } catch let error as KeyPathError {
                    guard case .configuration(.validationFailed) = error else { throw error }
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testEnsureRefusesShiftedActionsAndReorderedChords() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        var chord = CustomRule(input: "j k", action: .keystroke(key: "x"))
        chord.isEnabled = false
        let shifted = CustomRule(input: "f14", action: .keystroke(key: "a"), shiftedOutput: "b")
        try await store.saveRules([chord, shifted])
        let before = try Data(contentsOf: file)
        for row in [EnsureSpec(input: "k j", output: "y"), .init(input: "f14", output: "hyper"), .init(input: "f14", output: "meh")] {
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([row], dryRun: preview)
                    XCTFail("Unexpected edit")
                } catch is CLIConflictError {
                } catch let error as KeyPathError {
                    guard case .configuration(.validationFailed) = error else { throw error }
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testEnsureAppliesRetryAndRejectsAmbiguousBatches() async throws {
        for args in [["f14", "a"], ["--from-file", "rows.json"]] {
            let retry = try RuleEnsure.parse(args + ["--apply"])
            XCTAssertTrue(retry.shouldApplyOrHint(changed: false))
            let preview = try RuleEnsure.parse(args + ["--apply", "--dry-run"])
            XCTAssertFalse(preview.shouldApplyOrHint(changed: true))
            XCTAssertFalse(preview.shouldApplyOrHint(changed: false))
            XCTAssertFalse(try RuleEnsure.parse(args).shouldApplyOrHint(changed: false))
        }
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for preview in [true, false] {
                for bad in [EnsureSpec(input: "f14", output: "b"), .init(input: "b", output: "a\u{0}invalid"),
                            .init(input: "b", output: "b", hold: "a\u{0}invalid")]
                {
                    do {
                        _ = try await facade.ensureRules([.init(input: "f14", output: "a"), bad], dryRun: preview)
                        XCTFail("Invalid row")
                    } catch let error as KeyPathError {
                        guard case .configuration(.validationFailed) = error else { throw error }
                    }
                    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                }
            }
        }
    }

    func testEnsureRejectsUncertainCollectionAndDoesNotWidenRemoval() async throws {
        let alt = RuleCollection(name: "Old Alt", summary: "", category: .custom,
                                 mappings: [KeyMapping(input: "alt", action: .keystroke(key: "x"))], isEnabled: true)
        let (facade, store, directory) = try makeFacade(collections: [alt])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let spaced = CustomRule(input: "left shift", action: .keystroke(key: "a"))
        let nav = CustomRule(input: "lsft", action: .keystroke(key: "b"), targetLayer: .navigation)
        try await store.saveRules([spaced, nav])
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "lalt", output: "y")], dryRun: preview)
                XCTFail("Conflicting legacy alias")
            } catch let error as KeyPathError {
                guard case .configuration(.validationFailed) = error else { throw error }
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        _ = try await facade.removeRemap(input: "lsft")
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.map(\.id), [spaced.id])
    }

    func testEnsureLeavesPunctuationToRulesEditor() async throws {
        for (literal, name) in [("-", "min"), ("=", "eql"), ("`", "grv")] {
            let (facade, store, directory) = try makeFacade(collections: [])
            defer { try? FileManager.default.removeItem(at: directory) }
            try await store.saveRules([CustomRule(input: literal, action: .keystroke(key: "a"))])
            let file = await store.persistenceURL
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: name, output: "b")], dryRun: preview)
                    XCTFail("Duplicate punctuation")
                } catch let error as KeyPathError {
                    guard case .configuration(.validationFailed) = error else { throw error }
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
        var symbols = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.autoShiftSymbols })
        symbols.isEnabled = true
        let (facade, _, directory) = try makeFacade(collections: [symbols])
        defer { try? FileManager.default.removeItem(at: directory) }
        for preview in [true, false] {
            let changes = try await facade.ensureRules([.init(input: "f14", output: "a")], dryRun: preview)
            XCTAssertEqual(changes, [.created])
        }
    }

    func testEnsureRefusesRawActionsAndAmbiguousSelectors() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(input: "f14", action: .rawKanata("f21")), CustomRule(input: "left shift", action: .keystroke(key: "a"))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for preview in [true, false] {
                for row in [EnsureSpec(input: "f14", output: "f21"), .init(input: "lsft", output: "esc")] {
                    do {
                        _ = try await facade.ensureRules([row], dryRun: preview)
                        XCTFail("Uncertain rule")
                    } catch is CLIConflictError {
                    } catch let error as KeyPathError {
                        guard case .configuration(.validationFailed) = error else { throw error }
                    }
                    XCTAssertEqual(try Data(contentsOf: file), before)
                }
            }
        }
    }

    func testEnsureRejectsUnsupportedPhysicalInputsAndRechecksReplacement() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: "lpar", output: "a")], dryRun: preview)
                    XCTFail("Unsupported physical key")
                } catch let error as KeyPathError {
                    guard case .configuration(.validationFailed) = error else { throw error }
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
            try await store.saveRules([CustomRule(input: "nubs", action: .keystroke(key: "a"))])
            do { _ = try await facade.addSimpleRemap(input: "f14", output: "a") } catch { XCTFail("ISO mapping blocked edit") }
        }
        try await store.saveRules([CustomRule(title: "Shortcut", input: "f", action: .keystroke(key: "x"))])
        let before = try Data(contentsOf: file)
        for strategy in [CLIConflictStrategy.replace, .merge] {
            do {
                _ = try await facade.addRule(input: "f", action: .keystroke(key: "z"), behavior: tapHoldF().behavior, title: "Shortcut", onConflict: strategy)
                XCTFail("Collection still owns F")
            } catch is CLICollectionConflictError {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureRejectsExhaustedCapsReservation() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let rows = [EnsureSpec(input: "caps", output: "esc")] + (13 ... 20).map { EnsureSpec(input: "f\($0)", output: "a") }
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules(rows, dryRun: preview)
                XCTFail("No key left to manage Caps Lock")
            } catch let error as KeyPathError {
                guard case .configuration(.validationFailed) = error else { throw error }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testEnsureGuardsHandwrittenSourceAndKeystrokeExpressions() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("keypath.kbd")
        let source = ";; Generated by KeyPath\n;; Enabled: none\n(defsrc f13)(deflayer base sldr)\n(defvirtualkeys personal f3)\n(defseq personal (b c))"
        let file = await store.persistenceURL
        let expression = KeyAction.keystroke(key: "(multi a b)")
        let dual = DualRoleBehavior(tapAction: .keystroke(key: "a"), holdAction: expression)
        for rules in [[CustomRule(input: "f13", action: expression)], [CustomRule(input: "f13", action: .keystroke(key: "a"), behavior: .dualRole(dual))], []] {
            if rules.isEmpty { try source.write(to: config, atomically: true, encoding: .utf8) }
            try await store.saveRules(rules)
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: "f13", output: "x")], dryRun: preview)
                    XCTFail("Overwrote an advanced action or protected source")
                } catch is CLIConflictError {
                    XCTAssertFalse(rules.isEmpty)
                } catch {
                    XCTAssertTrue(rules.isEmpty)
                }
                XCTAssertEqual(try Data(contentsOf: file), before)
                if rules.isEmpty { XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), source) }
            }
        }
    }

    func testEnsureDoesNotOverwriteExternalEditsOrManualRetry() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        let (_, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let config = directory.appendingPathComponent("keypath.kbd")
        let rule = CustomRule(input: "f14", action: .keystroke(key: "a"))
        let external = try await store.encodedRules([rule, CustomRule(input: "f15", action: .keystroke(key: "b"))])
        let facade = RulesFacade(store: store, isolatedGate: ConfigurationOperationGate()) {
            try? external.write(to: file, options: .atomic)
            return []
        }
        for preview in [true, false] {
            try await store.saveRules([rule])
            do {
                _ = try await facade.ensureRules([.init(input: "f14", output: "b")], dryRun: preview)
                XCTFail("Missed external edit")
            } catch {
                XCTAssertEqual(try Data(contentsOf: file), external)
            }
            XCTAssertEqual(try Data(contentsOf: file), external)
        }
        let manual = Data("(defsrc f14 f15)(deflayer base a b)".utf8)
        try manual.write(to: config)
        let retry = RulesFacade(store: store, isolatedGate: ConfigurationOperationGate(), collectionLoader: { [] })
        for preview in [true, false] {
            do {
                _ = try await retry.ensureRules([.init(input: "f14", output: "a")], dryRun: preview)
                XCTFail("Unsafe retry")
            } catch {
                XCTAssertEqual(try Data(contentsOf: config), manual)
            }
            XCTAssertEqual(try Data(contentsOf: file), external)
        }
    }

    func testEnsureAllowsSequenceFragmentAndChecksRevisionAtWrite() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let source = "(defvirtualkeys mine f3)\n(defseq mine (a b))"
        let config = directory.appendingPathComponent("keypath.kbd")
        try source.write(to: config, atomically: true, encoding: .utf8)
        let revision = CustomRulesStore.Revision(files: ["customRules": file], before: [:])
        let external = try await store.encodedRules([CustomRule(input: "f15", action: .keystroke(key: "b"))])
        try external.write(to: file)
        do {
            try await store.saveRules([], expected: revision)
            XCTFail("Stale revision replaced the new file")
        } catch RecoverableRuleWrite.Failure.changedFile {}
        XCTAssertEqual(try Data(contentsOf: file), external)
        for preview in [true, false] {
            let result = try await facade.ensureRules([.init(input: "f14", output: "a")], dryRun: preview)
            XCTAssertEqual(result, [.created])
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), source)
        }
    }

    func testEnsureTracksGenerationFilesThroughApply() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        for name in ["AppKeymaps.json", "DeviceSelection.json", "keypath-apps.kbd", "keypath.kbd"] {
            let (_, store, directory) = try makeFacade(collections: [])
            defer { try? FileManager.default.removeItem(at: directory) }
            let changed = directory.appendingPathComponent(name)
            let file = await store.persistenceURL
            if name != "keypath.kbd" {
                let facade = RulesFacade(store: store, isolatedGate: ConfigurationOperationGate()) {
                    try? Data((name == "keypath-apps.kbd" ? ";; changed" : "[]").utf8).write(to: changed)
                    return []
                }
                do {
                    _ = try await facade.ensureRules([.init(input: "f14", output: "a")], dryRun: false)
                    XCTFail("Generation input changed")
                } catch RecoverableRuleWrite.Failure.changedFile {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            } else {
                let service = await MainActor.run { ConfigurationService.sessionTestService(configDirectory: directory.path) }
                let revision = CustomRulesStore.Revision(files: ["config": changed], before: [:])
                let handwritten = Data("(defsrc f14)(deflayer base b)".utf8)
                try handwritten.write(to: changed)
                do {
                    try await service.saveConfiguration(ruleCollections: [], mutationPermit: nil, ensureRevision: revision)
                    XCTFail("The retry overwrote a later edit")
                } catch RecoverableRuleWrite.Failure.changedFile {}
                XCTAssertEqual(try Data(contentsOf: changed), handwritten)
            }
        }
    }

    func testEnsureRetryKeepsEffectiveLeaderAfterPreferenceSave() throws {
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("tab")
        var navigation = RuleCollection(name: "Navigation", summary: "", category: .custom, mappings: [], isEnabled: true)
        navigation.momentaryActivator = MomentaryActivator(input: "space", targetLayer: .navigation, sourceLayer: .base)
        let original = try JSONEncoder().encode([leader, navigation])
        var persisted: Data?
        for first in [true, false] {
            let collections = try JSONDecoder().decode([RuleCollection].self, from: original)
            let current = LeaderKeyPreference(persistedData: persisted)
            let (effective, change) = LeaderKeyPreference.effectiveInputs(collections, current: current)
            XCTAssertEqual(change != nil, first)
            let app = LeaderKeyPreference.reconciled(from: collections, current: current)
            XCTAssertEqual(app?.key, "tab")
            XCTAssertNil(LeaderKeyPreference.reconciled(from: effective, current: change ?? current))
            if let change { persisted = try JSONEncoder().encode(change) }
            XCTAssertEqual(effective.last?.momentaryActivator?.input, "tab")
            let rule = CustomRule(input: "space", action: .keystroke(key: "esc"))
            XCTAssertTrue(AdmissionEngine.mappingConflicts(in: [rule].asRuleCollections() + effective, leaderKey: change ?? current).isEmpty)
        }
    }

    func testEnsureRejectsUnverifiedManagedPreamble() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        try await store.saveRules([CustomRule(input: "f14", action: .keystroke(key: "a"))])
        let config = directory.appendingPathComponent("keypath.kbd")
        let data = Data(";; Generated by KeyPath\n;; Enabled: none\n(defsrc f14 f15)(deflayer base a b)".utf8)
        try data.write(to: config)
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "f14", output: "a")], dryRun: preview)
                XCTFail("The preamble alone does not establish ownership")
            } catch let error as KeyPathError {
                guard case .configuration(.validationFailed) = error else { throw error }
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
            XCTAssertEqual(try Data(contentsOf: config), data)
        }
    }

    func testEnsureRejectsAppOverrideAndAddPreservesUnreadableStore() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let broken = Data("{".utf8)
        try broken.write(to: file)
        do {
            _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"))
            XCTFail("Unreadable source overwritten")
        } catch {
            XCTAssertEqual(try Data(contentsOf: file), broken)
        }
        XCTAssertEqual(try Data(contentsOf: file), broken)
        try await store.saveRules([])
        let before = try Data(contentsOf: file)
        let location = directory.appendingPathComponent("AppKeymaps.json")
        let apps = AppKeymapStore(fileURL: location)
        let keymap = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "c", action: .keystroke(key: "a"))])
        try await apps.encodedKeymaps([keymap]).write(to: location)
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "c", output: "x")], dryRun: preview)
                XCTFail("App override hides this rule")
            } catch let error as KeyPathError {
                XCTAssertTrue(error.localizedDescription.contains("app-specific"))
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureAndAddUseCapturedRulesAndRespectAppOwnership() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let original = CustomRule(input: "c", action: .keystroke(key: "b"))
        try await store.saveRules([original])
        let captured = try Data(contentsOf: file)
        try await store.saveRules([])
        let decoded = try await store.rulesForEdit(snapshot: captured)
        try captured.write(to: file, options: .atomic)
        XCTAssertEqual(decoded.map(\.id), [original.id])
        let location = directory.appendingPathComponent("AppKeymaps.json")
        let keymap = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "c", action: .keystroke(key: "a"))])
        try await AppKeymapStore(fileURL: location).encodedKeymaps([keymap]).write(to: location)
        for strategy in [CLIConflictStrategy.replace, .merge, .fail] {
            try await store.saveRules(strategy == .fail ? [] : [original])
            let before = try Data(contentsOf: file)
            do {
                _ = try await facade.addRule(input: "c", action: .keystroke(key: "x"), behavior: tapHoldF().behavior, onConflict: strategy)
                XCTFail("App-specific mapping hides this rule")
            } catch let error as KeyPathError {
                XCTAssertTrue(error.localizedDescription.contains("app-specific"))
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureRepairsLiteralModifiers() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let dual = DualRoleBehavior(tapAction: .keystroke(key: "esc"), holdAction: .keystroke(key: "hyper"))
        try await store.saveRules([CustomRule(input: "caps", action: .keystroke(key: "esc"), behavior: .dualRole(dual)),
                                   CustomRule(input: "f14", action: .keystroke(key: "meh"))])
        let specs = [EnsureSpec(input: "caps", output: "esc", hold: "hyper"), EnsureSpec(input: "f14", output: "meh")]
        for preview in [true, false] {
            let changes = try await facade.ensureRules(specs, dryRun: preview)
            XCTAssertEqual(changes, [.updated, .updated])
        }
        let saved = try await store.loadForMutation()
        guard case let .dualRole(updated) = saved.first?.behavior else { return XCTFail("Missing dual role") }
        XCTAssertEqual(updated.holdAction, .hyper)
        XCTAssertEqual(saved.last?.action, .meh)
        let replay = try await facade.ensureRules(specs, dryRun: false)
        XCTAssertEqual(replay, [.unchanged, .unchanged])
    }

    func testEnsureRejectsUnsupportedChordHold() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "f14", output: "z"), .init(input: "k j", output: "x", hold: "lsft")], dryRun: preview)
                XCTFail("Chord hold cannot be rendered")
            } catch {
                XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("chord"))
            }
            let saved = await store.loadRules()
            XCTAssertTrue(saved.isEmpty)
        }
    }

    func testEnsureKeepsTypedHyperAcrossReplayAndEdit() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let dual = DualRoleBehavior(tapAction: .keystroke(key: "esc"), holdAction: .hyper)
        try await store.saveRules([CustomRule(input: "caps", action: .keystroke(key: "esc"), behavior: .dualRole(dual))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            let result = try await facade.ensureRules([.init(input: "caps", output: "esc", hold: "hyper")], dryRun: preview)
            XCTAssertEqual(result, [.unchanged])
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        _ = try await facade.addTapHoldRemap(input: "caps", tap: "esc", hold: "hyper", timeout: 300)
        let saved = try await store.loadForMutation()
        guard case let .dualRole(updated) = saved.first?.behavior else { return XCTFail("Missing dual role") }
        XCTAssertEqual(updated.holdAction, .hyper)
        XCTAssertEqual(updated.tapTimeout, 300)
    }

    func testEnsureDoesNotPublishOverPendingRecovery() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = ["config": "keypath.kbd", "customRules": "CustomRules.json", "collections": "RuleCollections.json", "deviceTargetingManifest": "keypath-device-targeting.manifest"]
        let files = names.mapValues { directory.appendingPathComponent($0) }
        let contents = files.mapValues { _ in Data("[]".utf8) }
        let pending = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .rules)
        let file = await store.persistenceURL
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "f14", output: "x")], dryRun: preview)
                XCTFail("Consumed an uncommitted source")
            } catch { XCTAssertTrue(error.localizedDescription.contains("recovery is pending")) }
            XCTAssertEqual(try Data(contentsOf: file), contents["customRules"])
        }
        try RecoverableRuleWrite.rollback(pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testEnsureExcludesNeovimReferenceFromGlobalAdmission() async throws {
        var ref = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.neovimTerminal })
        ref.isEnabled = true
        let (facade, _, directory) = try makeFacade(collections: [ref])
        defer { try? FileManager.default.removeItem(at: directory) }
        for preview in [true, false] {
            let result = try await facade.ensureRules([.init(input: "space", output: "esc")], dryRun: preview)
            XCTAssertEqual(result, [.created])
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
    func testFacadeAllowsRuleWhenCollectionsFileIsAbsent() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kp-rule-noloader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))

        let result = try await RulesFacade(store: store, isolatedGate: ConfigurationOperationGate()).addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        guard case .created = result else {
            return XCTFail("Expected created, got \(result)")
        }
    }
}
