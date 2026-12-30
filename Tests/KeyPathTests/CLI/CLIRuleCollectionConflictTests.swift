@testable import KeyPathAppKit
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

    func testEnsureExcludesNeovimReferenceFromGlobalAdmission() async throws {
        var ref = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.neovimTerminal })
        ref.isEnabled = true
        let (facade, _, directory) = try makeFacade(collections: [ref])
        defer { try? FileManager.default.removeItem(at: directory) }
        for preview in [true, false] {
            let result = try await facade.ensureRules([.init(input: "spc", output: "esc")], dryRun: preview)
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

    func testEnsureRefusesCollectionActivatorBeforeWriting() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        _ = try await facade.addSimpleRemap(input: "f14", output: "z")
        let before = try Data(contentsOf: file)
        for dual in [false, true] {
            do {
                if dual {
                    _ = try await facade.addTapHoldRemap(input: "f", tap: "z", hold: "lctl")
                } else {
                    _ = try await facade.addSimpleRemap(input: "f", output: "z")
                }
                XCTFail("Collection owns F")
            } catch let error as CLICollectionConflictError {
                XCTAssertEqual(error.collectionNames, ["Home Row Arrows"])
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testEnsureChecksEveryRowBeforePreviewOrSave() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [arrows])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let first = EnsureSpec(input: "f14", output: "z")
        for preview in [true, false] {
            for input in ["f", "bad key"] {
                do {
                    _ = try await facade.ensureRules([first, .init(input: input, output: "x")], dryRun: preview)
                    XCTFail("Expected rejection")
                } catch is CLICollectionConflictError {
                    XCTAssertEqual(input, "f")
                } catch KeyPathError.configuration(.validationFailed) {
                    XCTAssertEqual(input, "bad key")
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
        }
        for preview in [true, false] {
            do {
                _ = try await facade.ensureRules([first, .init(input: "f14", output: "x")], dryRun: preview)
                XCTFail("Contradictory batch")
            } catch is CLIConflictError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        let result = try await facade.ensureRules([first, first], dryRun: false)
        XCTAssertEqual(result, [.created, .unchanged])
    }

    func testEnsureRechecksExistingRuleAndSelectedLeader() async throws {
        var arrows = try homeRowArrows()
        arrows.isEnabled = true
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("ralt")
        let (facade, store, directory) = try makeFacade(collections: [arrows, leader])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(title: "Named", input: "f", action: .keystroke(key: "z"))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for (key, out) in [("f", "z"), ("f", "x"), ("ralt", "esc")] {
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: key, output: out)], dryRun: preview)
                    XCTFail("Accepted competing owner for \(key) → \(out)")
                } catch let conflict as CLICollectionConflictError { XCTAssertEqual(conflict.input, key) }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testStoredActivatorRemainsReservedWhenLeaderChanges() async throws {
        let defaults = RuleCollectionCatalog().defaultCollections()
        var leader = try XCTUnwrap(defaults.first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("ralt")
        var vim = try XCTUnwrap(defaults.first { $0.id == RuleCollectionIdentifier.vimNavigation })
        vim.isEnabled = true
        let (facade, store, directory) = try makeFacade(collections: [leader, vim])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        for preview in [true, false, false] {
            do {
                _ = try await facade.ensureRules([.init(input: "spc", output: "esc")], dryRun: preview)
                XCTFail("Stored activator was ignored")
            } catch is CLICollectionConflictError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testRuleAddRejectsPrivateLayerAndInvalidInheritedValues() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let tap = KeyAction.keystroke(key: "x")
        let path = "kp-path-\(UUID().uuidString.lowercased())"
        for (hold, timeout) in [("lctl", 65536), ("kppl", 200)] {
            let role = DualRoleBehavior(tapAction: tap, holdAction: .keystroke(key: hold), holdTimeout: timeout)
            try await store.saveRules([CustomRule(input: "f14", action: tap, behavior: .dualRole(role))])
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.addRule(input: "f14", action: .keystroke(key: "esc"), onConflict: .merge, dryRun: preview)
                    XCTFail("Invalid inherited value")
                } catch KeyPathError.configuration(.validationFailed) {}
                do {
                    _ = try await facade.addRule(input: "f15", action: tap, targetLayer: path, dryRun: preview)
                    XCTFail("Reserved layer")
                } catch KeyPathError.configuration(.validationFailed) {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testShiftedOutputRequiresSimpleKeystrokeAfterMergeOrCreation() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let tap = KeyAction.keystroke(key: "esc")
        let role = DualRoleBehavior(tapAction: tap, holdAction: .keystroke(key: "lctl"))
        _ = try await facade.addRule(input: "f14", action: tap, shiftedOutput: "tab")
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            do {
                _ = try await facade.addRule(input: "f14", action: tap, behavior: .dualRole(role), onConflict: .merge, dryRun: preview)
                XCTFail("Merge would hide the existing shifted key")
            } catch KeyPathError.configuration(.validationFailed) {}
            XCTAssertEqual(try Data(contentsOf: file), before)
            do {
                _ = try await facade.addRule(input: "f15", action: .hyper, shiftedOutput: "tab", dryRun: preview)
                XCTFail("Shifted output cannot render a complex action")
            } catch KeyPathError.configuration(.validationFailed) {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testRuleAddRejectsInvalidShiftedOutputBeforePreviewOrWrite() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(input: "f13", action: .keystroke(key: "x"))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            for shifted in ["notarealkey", "~"] {
                do {
                    _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"), shiftedOutput: shifted, dryRun: preview)
                    XCTFail("Invalid shifted output")
                } catch KeyPathError.configuration(.validationFailed) {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testRuleAddRejectsUnknownInputsAndOversizedTapTimeouts() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        let tap = KeyAction.keystroke(key: "esc")
        let hold = KeyAction.keystroke(key: "lctl")
        let behavior = MappingBehavior.dualRole(DualRoleBehavior(tapAction: tap, holdAction: hold, tapTimeout: 65536))
        for preview in [true, false] {
            for (input, role) in [("kppl", nil), ("f14", behavior)] {
                do {
                    _ = try await facade.addRule(input: input, action: tap, behavior: role, dryRun: preview)
                    XCTFail("Invalid input or timeout")
                } catch KeyPathError.configuration(.validationFailed) {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    func testRuleAddChecksThePersistedLayerSpelling() async throws {
        let owner = RuleCollection(
            id: UUID(), name: "Window", summary: "Owns F14", category: .custom,
            mappings: [KeyMapping(input: "f14", action: .keystroke(key: "x"))],
            isEnabled: true, isSystemDefault: false, icon: "square", targetLayer: .custom("window")
        )
        let (facade, store, directory) = try makeFacade(collections: [owner])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        for prior in [[], [CustomRule(input: "f14", action: .keystroke(key: "z"), targetLayer: .custom("window"))]] {
            try await store.saveRules(prior)
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"), targetLayer: "Window", onConflict: .replace, dryRun: preview)
                    XCTFail("The persisted layer owns F14")
                } catch let conflict as CLICollectionConflictError { XCTAssertEqual(conflict.input, "f14") }
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testRuleAddAmbiguousInputDoesNotBlameAnExistingRule() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = await store.persistenceURL
        for preview in [true, false] {
            for input in ["shift", "left shift"] {
                do {
                    _ = try await facade.addRule(input: input, action: .keystroke(key: "esc"), dryRun: preview)
                    XCTFail("Ambiguous input")
                } catch let conflict as CLIConflictError {
                    XCTAssertFalse(conflict.description.contains("already exists"))
                }
            }
            do {
                _ = try await facade.addRule(input: "f14", action: .keystroke(key: "esc"), targetLayer: "bad)", dryRun: preview)
                XCTFail("Malformed layer")
            } catch KeyPathError.configuration(.validationFailed) {}
            let lookup = await facade.showRule(input: "lsft")
            XCTAssertNil(lookup)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testRuleReplacementCannotHideAnExistingLeaderConflict() async throws {
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("ralt")
        let (facade, store, directory) = try makeFacade(collections: [leader])
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.saveRules([CustomRule(title: "Named", input: "ralt", action: .keystroke(key: "x"))])
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        do {
            _ = try await facade.addRule(input: "ralt", action: .keystroke(key: "esc"), title: "Named", onConflict: .replace)
            XCTFail("Replacement kept the title but still conflicts with Leader")
        } catch let conflict as CLICollectionConflictError { XCTAssertEqual(conflict.input, "ralt") }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testRuleWritesRefuseAnAmbiguousDisabledAlias() async throws {
        for alias in ["left shift", "shift"] {
            let (facade, store, directory) = try makeFacade(collections: [])
            defer { try? FileManager.default.removeItem(at: directory) }
            var prior = CustomRule(input: alias, action: .keystroke(key: "x"))
            prior.isEnabled = false
            try await store.saveRules([prior])
            let file = await store.persistenceURL
            let before = try Data(contentsOf: file)
            for preview in [true, false] {
                do {
                    _ = try await facade.ensureRules([.init(input: "lsft", output: "esc")], dryRun: preview)
                    XCTFail("A disabled spelling still owns the editable slot")
                } catch is CLIConflictError {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
            do {
                _ = try await facade.addRule(input: "lsft", action: .keystroke(key: "esc"), onConflict: .replace)
                XCTFail("Do not create or overwrite an ambiguous alias")
            } catch is CLIConflictError {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testRuleReplacementCannotRemoveARuleFromAnotherLayer() async throws {
        let (facade, store, directory) = try makeFacade(collections: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await facade.addRule(input: "f14", action: .keystroke(key: "a"))
        let file = await store.persistenceURL
        let before = try Data(contentsOf: file)
        do {
            _ = try await facade.addRule(input: "f14", action: .keystroke(key: "b"), targetLayer: "nav", onConflict: .replace)
            XCTFail("A navigation edit cannot replace a base rule")
        } catch is CLIConflictError {}
        XCTAssertEqual(try Data(contentsOf: file), before)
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
        do {
            _ = try await facade.addRule(input: "f14", action: .keystroke(key: "z"))
            XCTFail("Add consumed an uncommitted source")
        } catch { XCTAssertTrue(error.localizedDescription.contains("recovery is pending")) }
        XCTAssertEqual(try Data(contentsOf: file), contents["customRules"])
        try RecoverableRuleWrite.rollback(pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    #if DEBUG
        func testEnsureRejectsMacroFallbackWhenBridgeUnavailable() async throws {
            let (facade, store, directory) = try makeFacade(collections: [])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = await store.persistenceURL
            let unavailable = BackendCapabilityProfile { _ in nil }
            try await BackendCapabilityProfile.$testOverride.withValue(unavailable) {
                for preview in [true, false] {
                    do {
                        _ = try await facade.ensureRules([.init(input: "f14", output: "kppl")], dryRun: preview)
                        XCTFail("Unexpected text macro")
                    } catch KeyPathError.configuration(.validationFailed) {}
                    do {
                        _ = try await facade.addRule(input: "f14", action: .keystroke(key: "kppl"), dryRun: preview)
                        XCTFail("Add accepted a text macro for a single key")
                    } catch KeyPathError.configuration(.validationFailed) {}
                    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                }
            }
        }
    #endif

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

        let result = try await RulesFacade(store: store, isolatedGate: ConfigurationOperationGate()).addRule(
            input: "f", action: tapHoldF().action, behavior: tapHoldF().behavior
        )

        guard case .created = result else {
            return XCTFail("Expected created, got \(result)")
        }
    }
}
