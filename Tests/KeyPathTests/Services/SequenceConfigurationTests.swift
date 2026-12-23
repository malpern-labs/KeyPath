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
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: ConfigurationOperationGate.lockFileURL(for: directory))
        try await super.tearDown()
    }

    private func editor(_ paths: [SequenceDefinition] = [.navigationPreset], trigger: String? = "f17") -> RuleCollection {
        RuleCollection(
            id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity, mappings: [],
            configuration: .sequences(SequencesConfig(sequences: paths, triggerKey: trigger))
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

    func testCatalogPresetsShareOneTriggerAndResolveToEnabledLayers() async throws {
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
            XCTAssertTrue(content.contains("\(path.virtualKey) (one-shot-press 5000 (layer-while-held \(path.targetLayer.kanataName)))"))
            XCTAssertTrue(rows.contains(.init(name: path.virtualKey, keys: path.kanataKeys)))
        }
    }

    func testSessionAcceptsEveryOfferedTriggerAndPathKey() async throws {
        let paths = SequenceDefinition.keyChoices.map {
            SequenceDefinition(name: $0, keys: [$0], action: .activateLayer(.navigation))
        }
        for key in SequencesConfig.triggerKeys {
            let candidate = try await service.generateConfiguration(
                ruleCollections: [nav, editor(paths, trigger: key)], customRules: [], preferenceDefaults: defaults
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
        XCTAssertTrue(mixed.contains("kp-seq-5eee0000-0000-0000-0000-000000000003 (spc n)"))
        let loaded = try await makeService().reload()
        XCTAssertEqual(loaded.sequences.map(\.keys), [["spc", "n"], ["O-(a b)", "z"], ["S-(x y)", ";"]])
        let repeated = try await save([nav, editor()], custom: custom)
        XCTAssertEqual(Data(mixed.utf8), Data(repeated.utf8))

        service = makeService()
        var renamed = SequenceDefinition.navigationPreset
        renamed.name = "New (name) ;;"
        renamed.keys = ["n", "1"]
        let edited = try await save([nav, editor([renamed])])
        XCTAssertTrue(edited.contains("\(renamed.virtualKey) (n 1)"))
        XCTAssertFalse(edited.contains("(spc n)"))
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
        let coordinator = SaveCoordinator(configurationService: service)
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

    func testPathOrTriggerConflictLeavesBothStoresAndCurrentConfigUntouched() async throws {
        let valid = try await save([nav, editor()])
        let custom = CustomRule(input: "f17", action: .keystroke(key: "esc"))
        let alias = SequenceDefinition(name: "Alias", keys: ["spc", "N"], action: .activateLayer(.navigation))
        let prefix = SequenceDefinition(name: "Short", keys: ["spc"], action: .activateLayer(.navigation))
        for (rules, overrides) in [
            ([nav, editor(trigger: "space")], []),
            ([nav, editor()], [custom]),
            ([nav, editor()], [CustomRule(input: "f17 a", action: .keystroke(key: "esc"))]),
            ([nav, editor([.navigationPreset, alias])], []),
            ([nav, editor([prefix, .navigationPreset])], []),
            ([nav, editor([.windowManagementPreset])], [])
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

    func testUnboundPresetsClaimNoKeyOrLayerUntilConfigured() async throws {
        let unbound = editor(SequencesConfig.defaultPresets.sequences, trigger: nil)
        _ = try await save([unbound])
        let unrelated = try await save([unbound, nav])
        XCTAssertFalse(unrelated.contains("(sequence "))
        XCTAssertFalse(unrelated.contains("(defseq"))
        let configured = try await save([nav, editor()])
        XCTAssertTrue(configured.contains("(sequence 500 hidden-suppressed)"))
        XCTAssertTrue(configured.contains(SequenceDefinition.navigationPreset.virtualKey))
    }

    func testBaseMappingInAnotherCollectionReportsBothTriggerOwnersBeforeGeneration() async throws {
        let other = RuleCollection(
            name: "Other", summary: "", category: .custom,
            mappings: [KeyMapping(input: "F17", action: .keystroke(key: "esc"))]
        )
        do {
            _ = try await service.generateConfiguration(
                ruleCollections: [nav, editor(), other], customRules: [], preferenceDefaults: defaults
            )
            XCTFail("Accepted a shadowed trigger")
        } catch let KeyPathError.configuration(.mappingConflicts(conflicts)) {
            let conflict = try XCTUnwrap(conflicts.first)
            XCTAssertEqual(conflict.inputKey, "f17")
            XCTAssertEqual(Set(conflict.conflictingCollections), ["Sequences", "Other"])
        }
    }

    func testAnAppShortcutCannotShadowTheTriggerThroughAnAlias() async throws {
        do {
            _ = try await service.generateConfiguration(
                ruleCollections: [nav, editor(trigger: "ralt")], customRules: [],
                appSpecificKeys: ["Right Option"], preferenceDefaults: defaults
            )
            XCTFail("Accepted an app-specific mapping on the sequence trigger")
        } catch is KeyPathError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnknownDestinationIncludesManualConflictsAndEditedManagedBodyFailBeforeWrite() async throws {
        let original = try await save([nav, editor()])
        for source in [
            original + "\n(defseq missing (a b))",
            original + "\n(defvirtualkeys \(SequenceDefinition.navigationPreset.virtualKey) f3)(defseq \(SequenceDefinition.navigationPreset.virtualKey) (a))",
            original + "\nstray (defvirtualkeys personal f3)(defseq personal (b))",
            original + "\n(include user.kbd)",
            original + "\n(defvirtualkeys personal f3)(defseq personal (spc n z))",
            original + "\n(defvirtualkeys personal f3)(defseq personal (spc n))",
            original + "\n(defseq invalid (O-(a b) x)",
            original.replacingOccurrences(of: "(spc n)", with: "(spc k)"),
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
