import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class SequenceConfigurationTests: KeyPathTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "SequenceConfigurationTests.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
    private lazy var customRules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
    private lazy var service = makeService()
    private var file: URL {
        directory.appendingPathComponent("keypath.kbd")
    }

    private let nav = RuleCollection(
        name: "Navigation", summary: "Move left", category: .custom,
        mappings: [KeyMapping(input: "h", action: .keystroke(key: "left"))], targetLayer: .navigation
    )

    private func makeService() -> ConfigurationService {
        .sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: customRules)
    }

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        try selectLeader("rctl")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: ConfigurationOperationGate.lockFileURL(for: directory))
        try await super.tearDown()
    }

    private func selectLeader(_ key: String, enabled: Bool = true) throws {
        let leader = LeaderKeyPreference(key: key, targetLayer: .navigation, enabled: enabled)
        try defaults.set(JSONEncoder().encode(leader), forKey: PreferencesService.leaderKeyPreferenceKey)
    }

    private func editor(_ paths: [SequenceDefinition] = [.navigationPreset]) -> RuleCollection {
        RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity, mappings: [],
            configuration: .sequences(SequencesConfig(sequences: paths))
        )
    }

    @discardableResult
    private func save(_ rules: [RuleCollection], custom: [CustomRule] = []) async throws -> String {
        try await service.saveRuleState(
            ruleCollections: rules, customRules: custom, collectionStore: collections, customStore: customRules,
            preferenceDefaults: defaults
        )
        return try String(contentsOf: file, encoding: .utf8)
    }

    func testCatalogPresetsShareOneLeaderAndResolveToEnabledLayers() async throws {
        var rules = RuleCollectionCatalog().defaultCollections()
        let destinations = [RuleCollectionIdentifier.windowSnapping, RuleCollectionIdentifier.launcher, RuleCollectionIdentifier.vimNavigation]
        for index in rules.indices {
            if destinations.contains(rules[index].id) {
                rules[index].isEnabled = true
            } else if rules[index].id == RuleCollectionIdentifier.sequences {
                rules[index] = editor(SequencesConfig.defaultPresets.sequences)
            }
        }
        let content = try await save(rules)
        XCTAssertEqual(content.components(separatedBy: "(sequence 500 hidden-suppressed)").count, 2)
        let rows = KanataDefseqParser.parseSequences(from: content)
        for path in SequencesConfig.defaultPresets.sequences {
            let layer = try XCTUnwrap(path.targetLayer)
            XCTAssertTrue(content.contains("\(path.virtualKey) (one-shot-press 5000 (layer-while-held \(layer.kanataName)))"))
            XCTAssertTrue(rows.contains(.init(name: path.virtualKey, keys: path.kanataKeys)))
        }
    }

    func testAllTreeActionsAndCustomLinksRoundTripBesideHandwrittenPaths() async throws {
        let manual = ";; My edits\n(defvirtualkeys personal f4)\n(defseq personal (g p))\n"
        try manual.write(to: file, atomically: true, encoding: .utf8)
        let choices = LeaderAction.choices.map(\.action) + [.launchApp(name: "Fixture", bundleId: "example.fixture")]
        XCTAssertTrue(choices.contains { if case .systemAction = $0 { true } else { false } })
        XCTAssertTrue(choices.contains { if case .windowAction = $0 { true } else { false } })
        XCTAssertEqual(Set(choices).count, choices.count)
        let direct = choices.enumerated().map { index, action in
            SequenceDefinition(name: action.displayName, keys: ["w", String(index / 10), String(index % 10)], action: .perform(action))
        }
        var link = SequenceDefinition.navigationPreset
        link.bindings = ["k": .original("h"), "h": .perform(.keystroke(key: "right"))]
        let paths = [link, .init(name: "Group", keys: ["w"], action: .group)] + direct
        let roundTrip = try JSONDecoder().decode([SequenceDefinition].self, from: JSONEncoder().encode(paths))
        XCTAssertEqual(roundTrip, paths)
        let content = try await save([nav, editor(roundTrip)])
        XCTAssertTrue(content.hasSuffix(manual))
        XCTAssertEqual(try HandwrittenSequences.read(content).paths, [.init(name: "personal", keys: ["g", "p"])])
        XCTAssertEqual(KanataDefseqParser.parseSequences(from: content).count, direct.count + 2)
        let replaced = try await save([nav, editor()])
        XCTAssertFalse(replaced.contains("kp-path-"))
        XCTAssertTrue(replaced.hasSuffix(manual))
    }

    func testSavedTreeReopensWithGroupsLocalEditsAndHandwrittenNeighbors() async throws {
        let manual = ";; Personal\n(defvirtualkeys personal b)\n(defseq personal (g p))\n"
        try manual.write(to: file, atomically: true, encoding: .utf8)
        let tree = LeaderTree(config: .init(sequences: [.navigationPreset]), collections: [nav], defaults: defaults)
        try tree.showHandwritten(HandwrittenSequences.read(manual).paths)
        XCTAssertNil(tree.add(.group, name: "Windows", key: "w", under: []))
        XCTAssertNil(tree.add(.group, name: "Tools", key: "t", under: ["w"]))
        XCTAssertNil(tree.add(.perform(.keystroke(key: "up")), name: "Up", key: "2", under: ["w", "t"]))
        XCTAssertNil(tree.add(.perform(.keystroke(key: "M-c")), name: "Copy", key: "c", under: ["w"]))
        tree.assign(["n", "h"], to: .keystroke(key: "right"))
        XCTAssertNil(tree.problem)
        let content = try await save([nav, editor(tree.config.sequences)])
        XCTAssertTrue(content.hasSuffix(manual))

        let fresh = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let saved = try await fresh.loadForMutation()
        let config = try XCTUnwrap(saved.compactMap(\.configuration.sequencesConfig).first)
        let reopened = LeaderTree(config: config, collections: saved, defaults: defaults)
        try reopened.showHandwritten(HandwrittenSequences.read(content).paths)
        XCTAssertEqual(reopened.config, tree.config)
        XCTAssertEqual(reopened.nodes[["w", "t"]]?.row.title, "Tools")
        XCTAssertEqual(reopened.nodes[["w", "t", "2"]]?.action, .keystroke(key: "up"))
        XCTAssertEqual(reopened.nodes[["w", "c"]]?.action, .keystroke(key: "M-c"))
        XCTAssertEqual(reopened.nodes[["n", "h"]]?.action, .keystroke(key: "right"))
        XCTAssertEqual(reopened.nodes[["g", "p"]]?.handwritten, true)
        XCTAssertFalse(reopened.dirty)
        XCTAssertNil(reopened.problem)
    }

    func testEditedPunctuationDoesNotAddDuplicatePhysicalInputs() async throws {
        var layer = nav
        layer.mappings += [
            KeyMapping(input: "-", action: .keystroke(key: "right")),
            KeyMapping(input: "equal", action: .keystroke(key: "up")),
        ]
        var link = SequenceDefinition.navigationPreset
        link.bindings = ["min": .perform(.keystroke(key: "left")), "eql": .original("min")]
        let content = try await save([layer, editor([link])])
        XCTAssertTrue(try content.contains(XCTUnwrap(link.destinationLayer)))
        let forms = try XCTUnwrap(KanataConfigTokenizer.expressions(in: content[...]))
        let source = try XCTUnwrap(forms.first { KanataConfigTokenizer.head(of: $0) == "defsrc" })
        let inputs = try XCTUnwrap(KanataConfigTokenizer.expressions(in: source.dropFirst().dropLast()))
            .dropFirst().map { SequenceDefinition.sourceKey(String($0)) }
        XCTAssertEqual(inputs.filter { $0 == "min" }.count, 1)
        XCTAssertEqual(inputs.filter { $0 == "eql" }.count, 1)
        XCTAssertEqual(inputs.count, Set(inputs).count)
        let direct = SequenceDefinition(name: "Minus", keys: ["-"], action: .perform(.keystroke(key: "left")))
        let alias = SequenceDefinition(name: "Alias", keys: ["min"], action: .perform(.keystroke(key: "up")))
        XCTAssertTrue(SequencesConfig(sequences: [direct, alias]).hasConflicts)
    }

    func testImportedActionsCannotInjectKanataSyntax() {
        for action in [KeyAction.rawKanata("(cmd example)"), .keystroke(key: "(multi a b)"),
                       .launchApp(name: "App", bundleId: "x\") (cmd example)"), .systemAction(id: "test-injected")]
        {
            let leaf = SequenceDefinition(name: "Example", keys: ["a"], action: .perform(action))
            XCTAssertFalse(leaf.isValid)
            var link = SequenceDefinition.navigationPreset
            link.bindings = ["h": .perform(action)]
            XCTAssertFalse(link.isValid)
            XCTAssertEqual(KanataConfiguration.renderSequenceActions(.init(sequences: [link, leaf])), "")
        }
    }

    func testSessionAcceptsEveryOfferedLeaderAndPathKey() async throws {
        let paths = SequenceDefinition.keyChoices.map {
            SequenceDefinition(name: $0, keys: [$0], action: .activateLayer(.navigation))
        }
        let leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        let choices = try XCTUnwrap(leader.configuration.singleKeyPickerConfig?.presetOptions)
        XCTAssertEqual(Set(choices.map(\.output)), ["space", "tab", "grv", "caps", "rctl", "ralt"])
        for key in choices.map(\.output) {
            try selectLeader(key)
            let candidate = try await service.generateConfiguration(
                ruleCollections: [nav, editor(paths)], customRules: [], preferenceDefaults: defaults
            )
            let validation = await service.validateConfiguration(candidate.content)
            XCTAssertTrue(validation.isValid, "\(key) \(validation.errors)")
            XCTAssertEqual(candidate.sequences.count, paths.count)
        }
    }

    func testUnrelatedEditThenReplaceDisableAndDeleteKeepsHandwrittenBytes() async throws {
        let manual = """

        ;; My mappings (including a name that looks generated)
        (defvirtualkeys
            kp-seq-5eee0000-0000-0000-0000-000000000001 f3
            shifted (macro f1 f2))
        (defseq kp-seq-5eee0000-0000-0000-0000-000000000001 (O-(a b) z))
        #| (defseq ignored (a)) |#
        (defseq shifted (S-(x y) ;)) ;; keep (this too

        """
        let generated = try await save([nav, editor()])
        try (generated + manual).write(to: file, atomically: true, encoding: .utf8)

        let custom = [CustomRule(input: "c", action: .keystroke(key: "d"))]
        let mixed = try await save([nav, editor()], custom: custom)
        XCTAssertTrue(mixed.utf8.suffix(manual.utf8.count).elementsEqual(manual.utf8))
        XCTAssertTrue(mixed.contains("kp-seq-5eee0000-0000-0000-0000-000000000003 (n)"))
        let loaded = try await makeService().reload()
        XCTAssertEqual(loaded.sequences.map(\.keys), [["n"], ["O-(a b)", "z"], ["S-(x y)", ";"]])
        let repeated = try await save([nav, editor()], custom: custom)
        XCTAssertEqual(Data(mixed.utf8), Data(repeated.utf8))

        service = makeService()
        var renamed = SequenceDefinition.navigationPreset
        renamed.name = "New (name) ;;"
        renamed.keys = ["n", "1"]
        let edited = try await save([nav, editor([renamed])])
        XCTAssertTrue(edited.contains("\(renamed.virtualKey) (n 1)"))
        XCTAssertFalse(edited.contains("(n)"))
        XCTAssertTrue(edited.hasSuffix(manual))

        var disabled = editor([renamed])
        disabled.isEnabled = false
        for rules in [[nav, disabled], [nav, editor([])], [nav]] {
            let saved = try await save(rules)
            XCTAssertTrue(saved.hasSuffix(manual))
            XCTAssertFalse(saved.contains(renamed.virtualKey))
            XCTAssertFalse(saved.contains("hidden-suppressed"))
            XCTAssertEqual(KanataDefseqParser.parseSequences(from: saved).count, 2)
        }
    }

    func testAppSpecificSaveKeepsBothKindsOfSequencesAndProtectsTheInclude() async throws {
        let generated = try await save([nav, editor()])
        let manual = "\r\n;; My shortcut 🎹\r\n(defvirtualkeys mine f3)\r\n(defseq mine (O-(a b) z))\r\n"
        try (generated + manual).write(to: file, atomically: true, encoding: .utf8)
        let apps = AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json"))
        let preferences = PreferencesService(leaderDefaults: defaults, defaults: defaults, notificationCenter: NotificationCenter())
        let coordinator = SaveCoordinator(configurationService: service, preferences: preferences)
        let app = AppKeymap(bundleIdentifier: suite, displayName: "Test app", overrides: [
            AppKeyOverride(inputKey: "c", action: .keystroke(key: "d"))
        ])
        let saved = await coordinator.saveAppKeymaps(
            store: apps, mutate: { $0.append(app) },
            reloadHandler: { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
        )
        guard saved.success else { return XCTFail(saved.error?.localizedDescription ?? "Save failed") }
        let content = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(content.contains("(include keypath-apps.kbd)"))
        XCTAssertTrue(content.contains(SequenceDefinition.navigationPreset.virtualKey))
        XCTAssertTrue(content.utf8.suffix(manual.utf8.count).elementsEqual(manual.utf8))

        let include = directory.appendingPathComponent("keypath-apps.kbd")
        let edited = try String(contentsOf: include, encoding: .utf8) + "\n(defvirtualkeys other f5)(defseq other (o))"
        try edited.write(to: include, atomically: true, encoding: .utf8)
        do {
            try await save([nav])
            XCTFail("Dropped sequences from the app-specific include")
        } catch is KeyPathError {}
        XCTAssertEqual(try Data(contentsOf: file), Data(content.utf8))
        XCTAssertEqual(try Data(contentsOf: include), Data(edited.utf8))
    }

    func testDirectSaveRequiresMoreThanAGeneratedHeader() async throws {
        let manual = "\n(defvirtualkeys personal f3)\n(defseq personal (b c))"
        let forged = ";; Generated by KeyPath\n;; Enabled: none\n(defsrc f13)(deflayer base sldr)" + manual
        try forged.write(to: file, atomically: true, encoding: .utf8)
        do {
            try await service.saveConfiguration(ruleCollections: [nav], mutationPermit: nil, preferenceDefaults: defaults)
            XCTFail("Direct save discarded the handwritten trigger")
        } catch is KeyPathError {}
        XCTAssertEqual(try Data(contentsOf: file), Data(forged.utf8))
    }

    func testDirectSavesKeepAStandaloneFragmentAndNoLongerEmitRemovedManagedRows() async throws {
        let manual = "(deffakekeys personal f3)\n(defseq personal (b c))"
        try manual.write(to: file, atomically: true, encoding: .utf8)
        for rules in [[nav, editor()], [nav], [nav]] {
            try await service.saveConfiguration(ruleCollections: rules, mutationPermit: nil, preferenceDefaults: defaults)
            let content = try String(contentsOf: file, encoding: .utf8)
            XCTAssertTrue(content.hasSuffix(manual))
            XCTAssertEqual(KanataDefseqParser.parseSequences(from: content).count, rules.count)
        }
    }

    func testDirectSaveAcceptsOnlyTheHandwrittenSuffixAddedToAKnownFile() async throws {
        try await service.saveConfiguration(ruleCollections: [nav], mutationPermit: nil, preferenceDefaults: defaults)
        let generated = try String(contentsOf: file, encoding: .utf8)
        let manual = "\n;; personal\n(defvirtualkeys personal f3)\n(defseq personal (b c))"
        try (generated + manual).write(to: file, atomically: true, encoding: .utf8)
        try await service.saveConfiguration(ruleCollections: [nav, editor()], mutationPermit: nil, preferenceDefaults: defaults)
        let content = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(content.hasSuffix(manual))
        XCTAssertTrue(content.contains(SequenceDefinition.navigationPreset.virtualKey))
    }

    func testDirectSavePreservesSequencesAppendedAfterChordGroups() async throws {
        let group = ChordGroup(
            id: UUID(), name: "jk", timeout: 175,
            chords: [ChordDefinition(id: UUID(), keys: ["j", "k"], action: .keystroke(key: "esc"))]
        )
        let chords = RuleCollection(
            id: RuleCollectionIdentifier.chordGroups, name: "Chords", summary: "", category: .custom, mappings: [],
            configuration: .chordGroups(ChordGroupsConfig(groups: [group]))
        )
        try await service.saveConfiguration(ruleCollections: [nav, chords], mutationPermit: nil, preferenceDefaults: defaults)
        let generated = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(generated.contains("(defchords jk 175"))
        let manual = "\n;; Keep this\n(defvirtualkeys mine f4)(defseq mine (p))"
        try (generated + manual).write(to: file, atomically: true, encoding: .utf8)
        try await service.saveConfiguration(ruleCollections: [nav, chords, editor()], mutationPermit: nil, preferenceDefaults: defaults)
        let result = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(result.hasSuffix(manual))
        XCTAssertTrue(result.contains(SequenceDefinition.navigationPreset.virtualKey))
    }

    func testDirectSaveAcceptsLaterEditsToTheSameHandwrittenSection() async throws {
        let first = "(defvirtualkeys mine f3)\n(defseq mine (a b))"
        let replacement = "(defvirtualkeys mine f4)\n;; Revised\n(defseq mine (a c))"
        try first.write(to: file, atomically: true, encoding: .utf8)
        try await service.saveConfiguration(ruleCollections: [nav, editor()], mutationPermit: nil, preferenceDefaults: defaults)
        let original = try String(contentsOf: file, encoding: .utf8)
        let edited = original.replacingOccurrences(of: first, with: replacement)
        try edited.write(to: file, atomically: true, encoding: .utf8)
        try await service.saveConfiguration(ruleCollections: [nav], mutationPermit: nil, preferenceDefaults: defaults)
        let result = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(result.hasSuffix(replacement))
        XCTAssertFalse(result.contains(SequenceDefinition.navigationPreset.virtualKey))
    }

    func testDirectSaveRejectsAnExternalEditDuringValidation() async throws {
        try await service.saveConfiguration(ruleCollections: [nav], mutationPermit: nil, preferenceDefaults: defaults)
        let url = file
        let edited = try String(contentsOf: url, encoding: .utf8) + "\n(defvirtualkeys mine f4)(defseq mine (p))"
        service.onWillStageConfigurationWrite = { _ in
            do {
                try edited.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                XCTFail("Could not write the competing revision: \(error)")
            }
        }
        defer { service.onWillStageConfigurationWrite = nil }
        do {
            try await service.saveConfiguration(ruleCollections: [nav, editor()], mutationPermit: nil, preferenceDefaults: defaults)
            XCTFail("Overwrote a newer revision")
        } catch RecoverableRuleWrite.Failure.changedFile("config") {}
        XCTAssertEqual(try Data(contentsOf: url), Data(edited.utf8))
    }

    func testDeletedHandwrittenDefinitionDoesNotReturnFromCache() async throws {
        let generated = try await save([nav])
        let manual = "\n(defvirtualkeys extra f3)\n(defseq extra (; x))"
        try (generated + manual).write(to: file, atomically: true, encoding: .utf8)
        _ = try await service.reload()
        try generated.write(to: file, atomically: true, encoding: .utf8)
        let updated = try await save([nav, editor()])
        XCTAssertFalse(updated.contains("extra"))
    }

    func testPathOrLeaderConflictLeavesBothStoresAndCurrentConfigUntouched() async throws {
        let valid = try await save([nav, editor()])
        let custom = CustomRule(input: "rctl", action: .keystroke(key: "esc"))
        let alias = SequenceDefinition(name: "Alias", keys: ["N"], action: .activateLayer(.navigation))
        let prefix = SequenceDefinition(name: "Longer", keys: ["n", "a"], action: .activateLayer(.navigation))
        for (rules, overrides) in [
            ([nav, editor()], [custom]),
            ([nav, editor()], [CustomRule(input: "rctl a", action: .keystroke(key: "esc"))]),
            ([nav, editor([.navigationPreset, alias])], []),
            ([nav, editor([prefix, .navigationPreset])], [])
        ] {
            do {
                try await save(rules, custom: overrides)
                XCTFail("Saved conflicting or incomplete sequences")
            } catch is KeyPathError {}
            let stored = try await collections.loadForMutation()
            let overrides = try await customRules.loadForMutation()
            let current = await service.current()
            XCTAssertEqual(stored, [nav, editor()])
            XCTAssertTrue(overrides.isEmpty)
            XCTAssertEqual(current.content, valid)
            XCTAssertEqual(try Data(contentsOf: file), Data(valid.utf8))
        }
    }

    func testStagedLeaderWinsThenTheProfileWinsOverAnUnrelatedFallback() async throws {
        let generator = ConfigurationService(configDirectory: directory.path, fallbackLeaderPreference: {
            LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        })
        let staged = LeaderKeyPreference(key: "ralt", targetLayer: .navigation, enabled: true)
        let rules = [nav, editor()]
        let preview = try await generator.generateConfiguration(
            ruleCollections: rules, leaderKeyPreference: staged, preferenceDefaults: defaults
        )
        XCTAssertTrue(preview.content.contains("layer_nav_ralt (tap-hold 0"))
        let saved = try await generator.generateConfiguration(ruleCollections: rules, preferenceDefaults: defaults)
        XCTAssertTrue(saved.content.contains("layer_nav_rctl (tap-hold 0"))
        XCTAssertFalse(saved.content.contains("layer_nav_spc"))
    }

    func testChangingLeaderMovesTheTreeWithoutClaimingAnotherKey() async throws {
        let rules = [nav, editor()]
        let custom = [CustomRule(input: "f17", action: .keystroke(key: "esc"))]
        let content = try await save(rules, custom: custom)
        XCTAssertTrue(content.contains("(tap-hold 0 "))
        XCTAssertTrue(content.contains("layer_nav_rctl"))
        XCTAssertTrue(content.contains("(sequence 500 hidden-suppressed)"))
        let manual = "\n;; Leave this alone\n(defvirtualkeys personal f4)\n(defseq personal (spc p))"
        try (content + manual).write(to: file, atomically: true, encoding: .utf8)

        try selectLeader("space")
        let moved = try await save(rules, custom: custom)
        XCTAssertTrue(moved.contains("layer_nav_spc"))
        XCTAssertFalse(moved.contains("layer_nav_rctl"))
        XCTAssertTrue(moved.contains("(tap-hold-press 0 65535 (sequence 500 hidden-suppressed) XX)"))
        XCTAssertFalse(moved.contains("(one-shot-press 65000"))
        XCTAssertEqual(KanataDefseqParser.parseSequences(from: moved).map(\.keys), [["n"], ["spc", "p"]])
        XCTAssertTrue(moved.hasSuffix(manual))

        try selectLeader("space", enabled: false)
        let off = try await save(rules, custom: custom)
        XCTAssertFalse(off.contains("(sequence "))
        XCTAssertFalse(off.contains("kp-seq-"))
        XCTAssertTrue(off.hasSuffix(manual))
        let stored = try await collections.loadForMutation()
        XCTAssertEqual(stored, rules)
    }

    func testBaseMappingInAnotherCollectionReportsBothLeaderOwnersBeforeGeneration() async throws {
        let other = RuleCollection(
            name: "Other", summary: "", category: .custom,
            mappings: [KeyMapping(input: "RCTL", action: .keystroke(key: "esc"))]
        )
        do {
            _ = try await service.generateConfiguration(
                ruleCollections: [nav, editor(), other], customRules: [], preferenceDefaults: defaults
            )
            XCTFail("Accepted a shadowed Leader")
        } catch let KeyPathError.configuration(.mappingConflicts(conflicts)) {
            let conflict = try XCTUnwrap(conflicts.first)
            XCTAssertEqual(conflict.inputKey, "rctl")
            XCTAssertEqual(Set(conflict.conflictingCollections), ["Leader Key", "Other"])
        }
    }

    func testAnAppShortcutCannotShadowLeaderThroughAnAlias() async throws {
        try selectLeader("ralt")
        do {
            _ = try await service.generateConfiguration(
                ruleCollections: [nav, editor()], customRules: [],
                appSpecificKeys: ["Right Option": ["vk_app"]], preferenceDefaults: defaults
            )
            XCTFail("Accepted an app-specific mapping on Leader")
        } catch is KeyPathError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testLinkToALayerThatIsOffWaitsWithoutBlockingOtherRules() async throws {
        let window = RuleCollection(
            name: "Window", summary: "", category: .custom,
            mappings: [KeyMapping(input: "l", action: .keystroke(key: "right"))], targetLayer: .custom("window")
        )
        var off = window
        off.isEnabled = false
        let paths = editor([.navigationPreset, .windowManagementPreset])
        let rule = CustomRule(input: "v", action: .keystroke(key: "x"))

        let waiting = try await save([nav, off, paths], custom: [rule])
        XCTAssertEqual(KanataDefseqParser.parseSequences(from: waiting).map(\.keys), [["n"]])
        let customRules = await customRules.loadRules()
        XCTAssertEqual(customRules.map(\.input), ["v"])
        let saved = await collections.loadCollections().first { $0.id == paths.id }
        XCTAssertEqual(saved?.configuration, paths.configuration)

        let onlyWaiting = try await save([off, editor([.windowManagementPreset])], custom: [rule])
        XCTAssertFalse(onlyWaiting.contains("defseq"))

        let returned = try await save([nav, window, paths], custom: [rule])
        XCTAssertEqual(Set(KanataDefseqParser.parseSequences(from: returned).map(\.keys)), [["n"], ["w"]])
    }

    func testUnknownDestinationIncludesManualConflictsAndEditedManagedBodyFailBeforeWrite() async throws {
        let original = try await save([nav, editor()])
        for source in [
            original + "\n(defseq missing (a b))",
            original + "\n(defvirtualkeys \(SequenceDefinition.navigationPreset.virtualKey) f3)(defseq \(SequenceDefinition.navigationPreset.virtualKey) (a))",
            original + "\nstray (defvirtualkeys personal f3)(defseq personal (b))",
            original + "\n(include user.kbd)",
            original + "\n(defvirtualkeys personal f3)(defseq personal (n z))",
            original + "\n(defvirtualkeys personal f3)(defseq personal (n))",
            original + "\n(defseq invalid (O-(a b) x)",
            original.replacingOccurrences(of: "(n)", with: "(k)"),
            "(defsrc f13)(deflayer base sldr)(defvirtualkeys personal f3)(defseq personal (a))"
        ] {
            try source.write(to: file, atomically: true, encoding: .utf8)
            do {
                try await save([nav, editor()], custom: [CustomRule(input: "v", action: .keystroke(key: "w"))])
                XCTFail("Unsafe save accepted \(source.suffix(80))")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            let current = await service.current()
            XCTAssertEqual(current.content, original)
            XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
        }
    }
}
