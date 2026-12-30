import ArgumentParser
import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCLI
@testable import KeyPathCLISupport
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class RuleBookEditTests: XCTestCase {
    private func command(
        in directory: URL,
        body: @escaping @Sendable (CLIConfigurationOperation, ConfigFacade) async throws -> Void
    ) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await CLIConfigurationOperation.run(
            configDirectory: directory.path, operationGate: ConfigurationOperationGate(), preferenceDefaults: .init(defaults)
        ) { operation in
            try await body(operation, ConfigFacade(operation: operation, reloadHandler: { true }))
        }
    }

    func testLegacyProofRollbackCannotUnlinkAReplacement() throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let revision = try RuleBook.Revision(directory: fixture.directory)
        let proof = fixture.directory.appendingPathComponent("keypath-config.fingerprint")
        let other = Data("competing proof".utf8)
        XCTAssertThrowsError(try revision.withFingerprint(Data("legacy proof".utf8), beforeWithdrawal: {
            try other.write(to: proof, options: .atomic)
        }) { throw EnsureValidationError(message: "publication failed") })
        XCTAssertEqual(try Data(contentsOf: proof), other)
    }

    func testProjectedAppOverrideCannotClaimAnActiveLayerKey() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        var home = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.homeRowArrows })
        home.isEnabled = true
        try await fixture.collections.saveCollections([home])
        let incoming = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "f", action: .keystroke(key: "a"))])
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.collections.importCollections([], onConflict: .fail, dryRun: true, incomingApps: [incoming])
                XCTFail("An app alias hid a layer key")
            } catch KeyPathError.configuration(.mappingConflicts) {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("AppKeymaps.json").path))
    }

    func testShiftSymbolRendersAsPhysicalKey() {
        XCTAssertTrue(RuleBook.supportsShiftOutput("~"))
        XCTAssertEqual(KanataConfiguration.convertToForkAction("~"), "(multi lsft grv)")
    }

    func testNumericTextSurvivesCollectionImport() async throws {
        let mapping = KeyMapping(input: "f13", action: .keystroke(key: "123"), description: "Keep this")
        let source = RuleCollection(name: "Named", summary: "", category: .custom, mappings: [mapping], isEnabled: true)
        let exported = CLIExportedCollection(from: source)
        for replacing in [false, true] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await fixture.collections.saveCollections(replacing ? [source] : [])
            try await command(in: fixture.directory) { operation, config in
                _ = try await operation.collections.importCollection(exported, onConflict: .replace)
                _ = try await config.applyConfiguration()
            }
            let saved = try await fixture.collections.loadCollectionsForEditing()
            let actual = try XCTUnwrap(saved.first { $0.name == "Named" }?.mappings.first)
            if replacing {
                XCTAssertEqual(actual.id, mapping.id)
                // The test module shadows description with a printable mapping.
                let record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(actual)) as? [String: Any]
                XCTAssertEqual(record?["description"] as? String, "Keep this")
            }
            XCTAssertEqual(KanataBehaviorRenderer.render(actual), "(macro 1 2 3)")
            let text = try String(contentsOf: fixture.directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
            XCTAssertTrue(text.contains("(macro 1 2 3)"))
        }
    }

    func testSpacedAliasesUsePhysicalFallback() {
        let first = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [AppKeyOverride(inputKey: "left shift", action: .keystroke(key: "a"))])
        let second = AppKeymap(bundleIdentifier: "test.second", displayName: "Second", overrides: [AppKeyOverride(inputKey: "lsft", action: .keystroke(key: "b"))])
        let include = AppConfigGenerator.generate(from: [second, first])
        XCTAssertEqual(include.components(separatedBy: "(switch").count, 2)
        XCTAssertTrue(include.contains(" a break"))
        XCTAssertTrue(include.contains(" b break"))
        XCTAssertTrue(include.contains("() lsft break"))
        let ambiguous = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: first.overrides + second.overrides)
        XCTAssertEqual(AppConfigGenerator.detectDuplicateKeys(in: [ambiguous]).count, 1)
    }

    func testAppImportAcceptsOwnNewFingerprint() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])]
        try await command(in: directory) { operation, config in
            try await config.importKarabinerAppKeymaps(apps)
            _ = try await operation.collections.importCollections([], onConflict: .fail, dryRun: false)
            _ = try await config.applyConfiguration()
        }
    }

    func testPackPreviewPreservesHandwrittenKeyboard() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("keypath.kbd")
        try await fixture.collections.saveCollections(RuleCollectionCatalog().defaultCollections())
        let manual = Data("(defsrc a)\n(deflayer base b)\n".utf8)
        try manual.write(to: file)
        for preview in [true, false] {
            try await command(in: directory) { operation, _ in
                do {
                    _ = try await operation.packs.installPack(nameOrId: "home-row-arrows", dryRun: preview)
                    XCTFail("Allowed handwritten overwrite in preview \(preview)")
                } catch { XCTAssertEqual(try Data(contentsOf: file), manual) }
            }
        }
    }

    func testAppImportRefusesChangedIncludeBeforeEmptyBatch() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("keypath-apps.kbd")
        let apps = [AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])]
        try await command(in: directory) { operation, config in
            try await config.importKarabinerAppKeymaps(apps)
            let replacement = try Data(contentsOf: file) + Data("\n;; external edit\n".utf8)
            try replacement.write(to: file, options: .atomic)
            do {
                _ = try await operation.collections.importCollections([], onConflict: .fail, dryRun: false)
                XCTFail("Replaced a checked app revision")
            } catch { XCTAssertEqual(try Data(contentsOf: file), replacement) }
        }
    }

    func testPhysicalAliasesRouteBothApps() {
        let first = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [AppKeyOverride(inputKey: "-", action: .keystroke(key: "a"))])
        let second = AppKeymap(bundleIdentifier: "test.second", displayName: "Second", overrides: [AppKeyOverride(inputKey: "min", action: .keystroke(key: "b"))])
        let include = AppConfigGenerator.generate(from: [second, first])
        XCTAssertEqual(include.components(separatedBy: "(switch").count, 2)
        XCTAssertTrue(include.contains(" a break"))
        XCTAssertTrue(include.contains(" b break"))
        let ambiguous = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: first.overrides + second.overrides)
        XCTAssertEqual(AppConfigGenerator.detectDuplicateKeys(in: [ambiguous]).count, 1)
    }

    func testRefuseUnrenderableMacro() throws {
        XCTAssertThrowsError(try RuleBook.checkedBehavior(.macro(MacroBehavior(text: "🙂"))))
        XCTAssertThrowsError(try RuleBook.checkedBehavior(.macro(MacroBehavior(outputs: []))))
        XCTAssertNoThrow(try RuleBook.checkedBehavior(.macro(MacroBehavior(text: "abc"))))
    }

    func testDisplacedFileIsRecheckedAfterVerification() throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("owner")
        let prior = Data("prior".utf8)
        let manual = Data("other".utf8)
        try prior.write(to: file)
        let editor = try FileHandle(forWritingTo: file)
        defer { try? editor.close() }
        XCTAssertThrowsError(try RuleBook.Revision.publish(Data("after".utf8), replacing: prior, to: file, fileManager: .default, willPublish: nil, stage: DurableRuleFile.write) {
            try editor.write(contentsOf: manual)
            try editor.synchronize()
        })
        XCTAssertEqual(try Data(contentsOf: file), manual)
    }

    func testFreshAndReplacementImportsRenderSameNamedKey() async throws {
        let mapping = KeyMapping(input: "f13", action: .keystroke(key: "left shift"), description: "Keep this")
        let source = RuleCollection(name: "Named", summary: "", category: .custom, mappings: [mapping], isEnabled: true)
        let exported = CLIExportedCollection(from: source)
        for replacing in [false, true] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await fixture.collections.saveCollections(replacing ? [source] : [])
            try await command(in: fixture.directory) { operation, config in
                _ = try await operation.collections.importCollection(exported, onConflict: .replace)
                if replacing { _ = try await operation.collections.importCollection(exported, onConflict: .replace) }
                _ = try await config.applyConfiguration()
            }
            let saved = try await fixture.collections.loadCollectionsForEditing()
            let actual = try XCTUnwrap(saved.first { $0.name == "Named" }?.mappings.first)
            if replacing {
                XCTAssertEqual(actual.id, mapping.id)
                // The test module shadows description with a printable mapping.
                let record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(actual)) as? [String: Any]
                XCTAssertEqual(record?["description"] as? String, "Keep this")
            }
            XCTAssertEqual(KanataBehaviorRenderer.render(actual), "lsft")
            let text = try String(contentsOf: fixture.directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
            XCTAssertFalse(text.contains("(macro left lsft)"))
        }
    }

    func testCollectionRoundTripKeepsHomeRowActivation() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var arrows = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.homeRowArrows })
        arrows.isEnabled = true
        try await fixture.collections.saveCollections([arrows])
        let exported = CLIExportedCollection(from: arrows)
        try await command(in: fixture.directory) { operation, config in
            _ = try await operation.collections.importCollection(exported, onConflict: .replace)
            _ = try await config.applyConfiguration()
        }
        let saved = try await fixture.collections.loadCollectionsForEditing()
        let restored = try XCTUnwrap(saved.first { $0.id == arrows.id })
        XCTAssertEqual(restored.momentaryActivator?.input, "f")
        XCTAssertEqual(restored.mappings, arrows.mappings)
        let text = try String(contentsOf: fixture.directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(text.contains("(layer-while-held " + arrows.targetLayer.kanataName + ")"))
    }

    func testReferenceReplacementCannotHideGlobalMappings() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let reference = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.neovimTerminal })
        try await fixture.collections.saveCollections([reference])
        let incoming = CLIExportedCollection(from: RuleCollection(
            name: reference.name,
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "f13", action: .keystroke(key: "z"))],
            isEnabled: true
        ))
        let file = fixture.directory.appendingPathComponent("RuleCollections.json")
        let before = try Data(contentsOf: file)
        try await command(in: fixture.directory) { operation, config in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(incoming, onConflict: .replace, dryRun: preview)
                    XCTFail("Accepted a global mapping that cannot be emitted")
                } catch is EnsureValidationError {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
            _ = try await config.applyConfiguration()
        }
    }

    func testVimSequenceCollectionRoundTrip() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.mappings.contains { $0.action == .keystroke(key: "M-right ret") } })
        try await fixture.collections.saveCollections([vim])
        let exported = CLIExportedCollection(from: vim)
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false, false] {
                _ = try await operation.collections.importCollection(exported, onConflict: .replace, dryRun: preview)
            }
        }
        let saved = try await fixture.collections.loadCollectionsForEditing()
        XCTAssertEqual(saved.filter { $0.name == vim.name }.map(\.id), [vim.id])
        XCTAssertTrue(saved.contains { $0.name == vim.name && $0.mappings.contains { $0.action == .keystroke(key: "M-right ret") } })
    }

    func testSameNameCannotInheritAnAppConflict() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        let owners = ["x", "z"].map { RuleCollection(name: "Local", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: $0))], isEnabled: true) }
        do {
            try await RuleBook.validateOwnerChange(from: [owners[0]], to: [owners[1]], previousRules: [], rules: [], previousLeader: .default, leader: .default, directory: directory)
            XCTFail("Different owner inherited a conflict")
        } catch KeyPathError.configuration(.mappingConflicts) {}
    }

    func testPackPreviewAndSaveBothRequireChoiceForCustomRule() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"))])
        let directory = fixture.directory
        let file = directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        for preview in [true, false] {
            try await command(in: directory) { operation, _ in
                do {
                    _ = try await operation.packs.installPack(nameOrId: "home-row-arrows", dryRun: preview)
                    XCTFail("Claimed that installation could proceed without consent")
                } catch is CLIPackNeedsChoice {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testAppSaveRejectsShortcutRewrittenOnReload() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        var rule = CustomRule(input: "f13", action: .keystroke(key: "x"), notes: "Copy [base layer]")
        let added = await manager.saveCustomRule(rule)
        XCTAssertTrue(added)
        let file = await manager.customRulesStore.persistenceURL
        let before = try Data(contentsOf: file)
        rule.action = .keystroke(key: "c-c")
        let saved = await manager.saveCustomRule(rule)
        XCTAssertFalse(saved)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testPackPreviewAndSaveBothRejectAppActivator() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "f", action: .keystroke(key: "a"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        for preview in [true, false] {
            try await command(in: directory) { operation, _ in
                do {
                    _ = try await operation.packs.installPack(nameOrId: "home-row-arrows", dryRun: preview)
                    XCTFail("Permitted pack activator collision")
                } catch { XCTAssertTrue(error.localizedDescription.contains("App-Specific"), error.localizedDescription) }
            }
        }
    }

    func testMixedPreviewChecksAppBeforeReplacingCollection() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let owner = RuleCollection(name: "Old", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: "a"))], isEnabled: true)
        try await fixture.collections.saveCollections([owner])
        let replacement = CLIExportedCollection(from: RuleCollection(name: "Old", summary: "", category: .custom, mappings: [KeyMapping(input: "f14", action: .keystroke(key: "a"))], isEnabled: true))
        let incoming = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])
        try await command(in: fixture.directory) { operation, _ in
            do {
                _ = try await operation.collections.importCollections([replacement], onConflict: .replace, dryRun: true, incomingApps: [incoming])
                XCTFail("Accepted an impossible intermediate state")
            } catch KeyPathError.configuration(.mappingConflicts) {}
        }
    }

    func testCollectionImportKeepsReceiptUntilReload() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("RuleCollections.json")
        try await fixture.collections.saveCollections([])
        let before = try Data(contentsOf: file)
        let incoming = CLIExportedCollection(from: RuleCollection(name: "New", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: "a"))], isEnabled: true))
        try await command(in: directory) { operation, config in
            _ = try await operation.collections.importCollection(incoming)
            try before.write(to: file, options: .atomic)
            do {
                _ = try await config.applyConfiguration()
                XCTFail("Reloaded an intervening collection edit")
            } catch is KeyPathError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keypath.kbd").path))
        }
    }

    func testUnknownShiftOutputRefusedBeforeSave() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        let file = fixture.directory.appendingPathComponent("RuleCollections.json")
        let before = try Data(contentsOf: file)
        let bad = CLIExportedCollection(from: RuleCollection(
            name: "Typo",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "f13", action: .keystroke(key: "a"), shiftedOutput: "not-a-real-key")],
            isEnabled: true
        ))
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(bad, dryRun: preview)
                    XCTFail("Unknown Shift output accepted")
                } catch is EnsureValidationError {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testUnknownImportedKeystrokeCannotBecomeText() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let bad = CLIExportedCollection(from: RuleCollection(name: "Typo", summary: "", category: .custom, mappings: [KeyMapping(input: "a", action: .keystroke(key: "quot"))], isEnabled: true))
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(bad, dryRun: preview)
                    XCTFail("Unknown output accepted")
                } catch is EnsureValidationError {}
            }
        }
    }

    func testProjectedAppOverrideCannotClaimAnExistingCustomRule() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "s", action: .keystroke(key: "z"))])
        let incoming = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "s", action: .keystroke(key: "a"))])
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.collections.importCollections([], onConflict: .fail, dryRun: true, incomingApps: [incoming])
                XCTFail("An app alias hid a custom rule")
            } catch KeyPathError.configuration(.mappingConflicts) {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("AppKeymaps.json").path))
    }

    func testCollectionImportRefusesDuplicateSlotsAndManagedReplacement() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let owner = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.homeRowMods })
        try await fixture.collections.saveCollections([owner])
        try await InstalledPackTracker(fileURL: directory.appendingPathComponent("installed-packs.json")).upsert(InstalledPackRecord(packID: "com.keypath.pack.home-row-mods", version: "1.0.0"))
        let file = directory.appendingPathComponent("RuleCollections.json")
        let original = try Data(contentsOf: file)
        let managed = CLIExportedCollection(from: RuleCollection(name: owner.name, summary: "replacement", category: .custom, mappings: []))
        let duplicate = CLIExportedCollection(from: RuleCollection(
            name: "Duplicate",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "escape", action: .keystroke(key: "a")), KeyMapping(input: "esc", action: .keystroke(key: "b"))],
            isEnabled: true
        ))
        for preview in [true, false] {
            try await command(in: directory) { operation, _ in
                do {
                    _ = try await operation.collections.importCollection(duplicate, dryRun: preview)
                    XCTFail("Accepted a repeated alias")
                } catch is EnsureValidationError {}
                do {
                    _ = try await operation.collections.importCollection(managed, onConflict: .replace, dryRun: preview)
                    XCTFail("Replaced a managed collection")
                } catch is PackManagedCollectionError {}
            }
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }

    func testKarabinerPreviewAndCommitRejectWholeBatchOnLastConflict() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let source = directory.appendingPathComponent("karabiner.json")
        let json = """
        {"profiles":[{"name":"Test","selected":true,
          "simple_modifications":[{"from":{"key_code":"a"},"to":[{"key_code":"b"}]}],
          "complex_modifications":{"rules":[{"description":"Conflict","manipulators":[
            {"type":"basic","from":{"key_code":"f"},"to":[{"key_code":"z"}]}]}]}}]}
        """
        try Data(json.utf8).write(to: source)
        try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "y"))])
        try await command(in: directory) { operation, _ in
            let converted = try operation.collections.importFromKarabiner(data: Data(json.utf8), collectionName: nil, profileIndex: nil)
            XCTAssertEqual(converted.collections.count, 2)
            for preview in [true, false] {
                let cmd = try ImportKarabiner.parse([source.path, "--quiet"] + (preview ? ["--dry-run"] : []))
                do {
                    try await cmd.run(operation: operation)
                    XCTFail("Accepted conflicting batch")
                } catch KeyPathError.configuration(.mappingConflicts) {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("RuleCollections.json").path))
            }
        }
    }

    func testImportChecksChordMembersAndCanonicalizesNamedKeystrokes() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { operation, _ in
            let broken = CLIExportedCollection(from: RuleCollection(
                name: "Broken",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "a a b", action: .keystroke(key: "x"))],
                isEnabled: true
            ))
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(broken, dryRun: preview)
                    XCTFail("Allowed a repeated chord member")
                } catch is EnsureValidationError {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("RuleCollections.json").path))
            }
            let named = CLIExportedCollection(from: RuleCollection(
                name: "Named",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "f13", action: .keystroke(key: "left shift"))],
                isEnabled: true
            ))
            _ = try await operation.collections.importCollection(named)
            let saved = try await operation.collections.exportCollection(nameOrId: "Named")
            XCTAssertEqual(saved?.mappings.first?.action, .keystroke(key: "lsft"))
        }
    }

    func testCollectionPreviewKeepsAppAliasSpelling() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "-", action: .keystroke(key: "a"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        let incoming = CLIExportedCollection(from: RuleCollection(name: "Other", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: "z"))], isEnabled: true))
        try await command(in: directory) { operation, config in
            _ = try await config.applyConfiguration()
            for preview in [true, false] {
                _ = try await operation.collections.importCollection(incoming, dryRun: preview)
            }
            _ = try await config.applyConfiguration()
        }
    }

    func testProjectedAppImportPreservesHandwrittenInclude() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let incoming = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])]
        let file = directory.appendingPathComponent("keypath-apps.kbd")
        let original = Data("(defalias handwritten a)".utf8)
        try await command(in: directory) { operation, config in
            _ = try await config.applyConfiguration()
            try original.write(to: file)
            do {
                _ = try await operation.collections.importCollections([], onConflict: .fail, dryRun: true, incomingApps: incoming)
                XCTFail("Preview ignored a handwritten include")
            } catch AppConfigError.validationFailed {}
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }

    func testOfflineRepairRetainsProofWhenOnlyIncludeValidationFails() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "a", action: .keystroke(key: "b"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        let include = directory.appendingPathComponent("keypath-apps.kbd")
        let content = AppConfigGenerator.generate(from: apps)
        try content.write(to: include, atomically: true, encoding: .utf8)
        try await command(in: directory) { operation, config in
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
            _ = try await config.applyConfiguration()
        }
        let proof = directory.appendingPathComponent("keypath-config.fingerprint")
        let original = try Data(contentsOf: proof)
        try FileManager.default.removeItem(at: proof)
        try FileManager.default.removeItem(at: include)
        try await command(in: directory) { operation, _ in
            _ = try await operation.rules.removal(input: "f13", dryRun: false, repairOnly: true)
        }
        XCTAssertEqual(try Data(contentsOf: proof), original)
        try content.write(to: include, atomically: true, encoding: .utf8)
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
    }

    func testCollectionRemovalCanRepairIndependentConflicts() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let rows = ["f13", "f13", "f14", "f14"].enumerated().map { i, key in
            RuleCollection(name: "Broken-\(i)", summary: "", category: .custom, mappings: [KeyMapping(input: key, action: .keystroke(key: i % 2 == 0 ? "x" : "y"))], isEnabled: true)
        }
        try await fixture.collections.saveCollections(rows)
        let directory = fixture.directory
        try await command(in: directory) { operation, _ in
            let removed = try await operation.collections.deleteCollection(nameOrId: "Broken-0")
            XCTAssertTrue(removed)
        }
        try await command(in: directory) { _, config in
            do { _ = try await config.applyConfiguration(); XCTFail("Applied a remaining conflict") }
            catch KeyPathError.configuration(.mappingConflicts) {}
        }
        try await command(in: directory) { operation, _ in
            let removed = try await operation.collections.deleteCollection(nameOrId: "Broken-2")
            XCTAssertTrue(removed)
        }
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
    }

    func testImportRejectsLossyChordBeforePreviewOrWrite() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let incoming = CLIExportedCollection(from: RuleCollection(
            name: "Incoming",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "a b", action: .keystroke(key: "x"), shiftedOutput: "y")],
            isEnabled: true
        ))
        try await command(in: directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(incoming, dryRun: preview)
                    XCTFail("Dropped Shift output")
                } catch is EnsureValidationError {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("RuleCollections.json").path))
            }
        }
    }

    func testImportChecksActiveSequenceLeaderBeforeWriting() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let path = SequenceDefinition(name: "Next", keys: ["n", "p"], action: .perform(.keystroke(key: "right")))
        let paths = RuleCollection(id: RuleCollectionIdentifier.sequences, name: "Sequences", summary: "", category: .productivity,
                                   mappings: [], isEnabled: true, configuration: .sequences(.init(sequences: [path])))
        try await fixture.collections.saveCollections([paths])
        let directory = fixture.directory
        let file = directory.appendingPathComponent("RuleCollections.json")
        let before = try Data(contentsOf: file)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)
        try defaults.set(JSONEncoder().encode(leader), forKey: RecoverableRuleWrite.PreferenceRole.leader.key)
        let incoming = CLIExportedCollection(from: RuleCollection(
            name: "Incoming",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "space f", action: .keystroke(key: "z"))],
            isEnabled: true
        ))
        try await CLIConfigurationOperation.run(configDirectory: directory.path, operationGate: ConfigurationOperationGate(), preferenceDefaults: .init(defaults)) { operation in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(incoming, dryRun: preview)
                    XCTFail("Allowed an active Leader in a chord")
                } catch KeyPathError.configuration(.validationFailed) {}
                XCTAssertEqual(try Data(contentsOf: file), before)
            }
        }
    }

    func testSkippedCollectionImportReportsExistingRuleInPreviewAndSave() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("RuleCollections.json")
        let incoming = CLIExportedCollection(from: RuleCollection(name: "Work", summary: "new", category: .custom, mappings: [KeyMapping(input: "f19", action: .keystroke(key: "x"))]))
        try await command(in: directory) { operation, _ in
            _ = try await operation.collections.createCollection(name: "Work", category: "custom", summary: "original")
            let bytes = try Data(contentsOf: file)
            for preview in [true, false] {
                let result = try await operation.collections.importCollection(incoming, onConflict: .skip, dryRun: preview)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
                XCTAssertEqual(object["skipped"] as? Bool, true)
                XCTAssertEqual(result.summary, "original")
                XCTAssertEqual(try Data(contentsOf: file), bytes)
            }
        }
    }

    func testImportPreviewAndCommitRespectAppAndCustomOwners() async throws {
        for app in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            if app {
                let apps = directory.appendingPathComponent("AppKeymaps.json")
                let keymap = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "f", action: .keystroke(key: "b"))])
                try await AppKeymapStore(fileURL: apps).encodedKeymaps([keymap]).write(to: apps)
            } else {
                try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"))])
            }
            let incoming = CLIExportedCollection(from: RuleCollection(
                name: "Incoming",
                summary: "",
                category: .custom,
                mappings: [KeyMapping(input: "f", action: .keystroke(key: "x"))],
                isEnabled: true
            ))
            let source = directory.appendingPathComponent("incoming.json")
            try JSONEncoder().encode(incoming).write(to: source)
            for preview in [true, false] {
                try await command(in: directory) { operation, _ in
                    let cmd = try ImportCollection.parse([source.path, "--quiet"] + (preview ? ["--dry-run"] : []))
                    do {
                        try await cmd.run(facade: operation.collections)
                        XCTFail("Claimed an occupied key. App=\(app) preview=\(preview)")
                    } catch KeyPathError.configuration(.mappingConflicts) {}
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("RuleCollections.json").path))
            }
        }
    }

    func testImportCannotStrandAnExistingCustomRule() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "f", action: .keystroke(key: "z"))])
        let file = directory.appendingPathComponent("RuleCollections.json")
        let before = try? Data(contentsOf: file)
        let incoming = CLIExportedCollection(from: RuleCollection(name: "Incoming", summary: "", category: .custom, mappings: [KeyMapping(input: "f", action: .keystroke(key: "x"))], isEnabled: true))
        try await command(in: directory) { operation, config in
            _ = try await config.applyConfiguration()
            do {
                _ = try await operation.collections.importCollection(incoming)
                XCTFail("Imported a conflicting assignment")
            } catch KeyPathError.configuration(.mappingConflicts) {}
            XCTAssertEqual(try? Data(contentsOf: file), before)
            _ = try await config.applyConfiguration()
        }
    }

    func testRollbackPreservesCompetingKeyboardAndProof() throws {
        for existing in [true, false] {
            for role in ["config", "fingerprint"] {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                let directory = fixture.directory
                let files = ["config": directory.appendingPathComponent("keypath.kbd"), "fingerprint": directory.appendingPathComponent("keypath-config.fingerprint")]
                let file = try XCTUnwrap(files[role])
                let other = Data("newer external bytes".utf8)
                if existing { try Data("previous".utf8).write(to: file) }
                let pending = try RecoverableRuleWrite.stage(files: files, contents: files.mapValues { _ in Data("candidate".utf8) }, directory: directory, scope: .rawConfig)
                XCTAssertThrowsError(try RecoverableRuleWrite.rollback(pending, beforeRestore: { url in
                    if url == file { try other.write(to: file, options: .atomic) }
                }))
                XCTAssertEqual(try Data(contentsOf: file), other)
            }
        }
    }

    func testGeneratedJournalPreservesAnEditDuringPublication() throws {
        for existing in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let file = directory.appendingPathComponent("keypath.kbd")
            let proof = directory.appendingPathComponent("keypath-config.fingerprint")
            let old = Data("old".utf8)
            let other = Data("manual".utf8)
            let candidate = Data("generated".utf8)
            if existing { try old.write(to: file) }
            XCTAssertThrowsError(try RecoverableRuleWrite.stage(
                files: ["config": file, "fingerprint": proof], contents: ["config": candidate, "fingerprint": Data("proof".utf8)],
                directory: directory, scope: .rawConfig, expectedBefore: existing ? ["config": old] : [:],
                writeFile: { data, url in
                    if data == candidate { try other.write(to: file, options: .atomic) }
                    try DurableRuleFile.write(data, url)
                }
            ))
            XCTAssertEqual(try Data(contentsOf: file), other)
            XCTAssertFalse(FileManager.default.fileExists(atPath: proof.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(directory, scope: .rawConfig).path))
        }
    }

    func testAppAliasAndNavigationShareOnePhysicalSource() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "-", action: .keystroke(key: "a"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        let incoming = CLIExportedCollection(from: RuleCollection(
            name: "Other",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "-", action: .keystroke(key: "z"))],
            isEnabled: true,
            targetLayer: .navigation
        ))
        try await command(in: directory) { operation, config in
            _ = try await config.applyConfiguration()
            for preview in [true, false] {
                _ = try await operation.collections.importCollection(incoming, dryRun: preview)
            }
            _ = try await config.applyConfiguration()
        }
    }

    func testPackPreviewLeavesPendingJournalUntouched() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let names = [
            "config": "keypath.kbd",
            "customRules": "CustomRules.json",
            "collections": "RuleCollections.json",

            "deviceTargetingManifest": "keypath-device-targeting.manifest"
        ]
        let files = names.mapValues { directory.appendingPathComponent($0) }
        _ = try RecoverableRuleWrite.stage(files: files, contents: files.mapValues { _ in Data("[]".utf8) }, directory: directory, scope: .rules)
        let journal = RecoverableRuleWrite.journalURL(directory, scope: .rules)
        let bytes = try Data(contentsOf: journal)
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.packs.installPack(nameOrId: "vim-navigation", dryRun: true)
                XCTFail("Pack preview should refuse a pending journal")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("recovery is pending"))
            }
        }
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testCLICannotConsumeDeviceRestartOnPackAdmission() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let names = [
            "config": "keypath.kbd",
            "customRules": "CustomRules.json",
            "collections": "RuleCollections.json",
            "deviceSelection": "DeviceSelection.json",
            "deviceTargetingManifest": "keypath-device-targeting.manifest"
        ]
        let files = names.mapValues { directory.appendingPathComponent($0) }
        _ = try RecoverableRuleWrite.stage(files: files, contents: files.mapValues { _ in Data("[]".utf8) }, directory: directory, scope: .deviceRules)
        let journal = RecoverableRuleWrite.journalURL(directory, scope: .deviceRules)
        let bytes = try Data(contentsOf: journal)
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.packs.setCollection(nameOrId: "missing", enabled: true)
                XCTFail("An ordinary reload cannot finish device recovery")
            } catch {
                XCTAssertTrue(error.localizedDescription.lowercased().contains("restart"))
            }
        }
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testPackActivationCannotHideAppAlias() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "a"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        let owner = RuleCollection(name: "Local", summary: "", category: .custom, mappings: [KeyMapping(input: "f13", action: .keystroke(key: "z"))], isEnabled: false)
        try await fixture.collections.saveCollections([owner])
        let file = directory.appendingPathComponent("RuleCollections.json")
        let before = try Data(contentsOf: file)
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.packs.setCollection(nameOrId: "Local", enabled: true)
                XCTFail("Activated collection over an app key")
            } catch { XCTAssertTrue(error.localizedDescription.lowercased().contains("f13"), error.localizedDescription) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    func testRawActionImportRequiresEngineValidation() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let incoming = CLIExportedCollection(from: RuleCollection(
            name: "Bad",
            summary: "",
            category: .custom,
            mappings: [KeyMapping(input: "f13", action: .rawKanata("(invalid-action)"))],
            isEnabled: true
        ))
        try await command(in: directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(incoming, dryRun: preview)
                    XCTFail("Invalid raw action accepted")
                } catch KeyPathError.configuration(.validationFailed) {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("RuleCollections.json").path))
            }
        }
    }

    func testCLICannotConsumeDeviceRestartOnApply() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let names = [
            "config": "keypath.kbd",
            "customRules": "CustomRules.json",
            "collections": "RuleCollections.json",
            "deviceSelection": "DeviceSelection.json",
            "deviceTargetingManifest": "keypath-device-targeting.manifest"
        ]
        let files = names.mapValues { directory.appendingPathComponent($0) }
        _ = try RecoverableRuleWrite.stage(files: files, contents: files.mapValues { _ in Data("[]".utf8) }, directory: directory, scope: .deviceRules)
        let journal = RecoverableRuleWrite.journalURL(directory, scope: .deviceRules)
        let bytes = try Data(contentsOf: journal)
        try await command(in: directory) { _, config in
            do {
                _ = try await config.applyConfiguration()
                XCTFail("An ordinary reload cannot finish device recovery")
            } catch {
                XCTAssertTrue(error.localizedDescription.lowercased().contains("restart"))
            }
        }
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testEnsureCanonicalizationReportsChange() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"), shiftedOutput: "left shift", isEnabled: true)])
        try await command(in: directory) { operation, config in
            let changes = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "a")])
            XCTAssertEqual(changes, [.updated])
            _ = try await config.applyConfiguration()
        }
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules.first?.shiftedOutput, "lsft")
        let rendered = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertFalse(rendered.contains("(macro left lsft)"))
    }

    /// Exercise both entry points with the same legacy record. Even identical
    /// wrong outputs must fail, so check the intended action independently too.
    func testAppAndCLIEnablePersistAndRenderTheSameAction() async throws {
        let dance = MappingBehavior.tapOrTapDance(.tapDance(TapDanceBehavior(steps: [
            TapDanceStep(label: "one", action: .keystroke(key: "left shift")),
            TapDanceStep(label: "two", action: .keystroke(key: "esc"))
        ])))
        let cases: [(CustomRule, String)] = [
            (CustomRule(input: "f13", action: .keystroke(key: "left shift"), isEnabled: false), "lsft"),
            (CustomRule(input: "f13", action: .keystroke(key: "a"), isEnabled: false, behavior: dance), "(tap-dance 200 (lsft esc))")
        ]
        for (rule, expected) in cases {
            let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await fixture.rules.saveRules([rule])
            let added = await manager.saveCustomRule(rule)
            XCTAssertTrue(added)
            let toggled = await manager.toggleCustomRule(id: rule.id, isEnabled: true)
            XCTAssertTrue(toggled?.success == true)
            try await command(in: fixture.directory) { operation, config in
                _ = try await operation.rules.enableRule(input: "f13")
                _ = try await config.applyConfiguration()
            }
            let app = try await manager.customRulesStore.loadForMutation()
            let cli = try await fixture.rules.loadForMutation()
            let enabled = try XCTUnwrap(app.first { $0.id == rule.id })
            XCTAssertTrue(enabled.isEnabled)
            XCTAssertEqual(enabled, cli.first { $0.id == rule.id })
            XCTAssertEqual(KanataBehaviorRenderer.render(enabled.asKeyMapping()), expected)
            for file in [URL(fileURLWithPath: manager.configurationService.configurationPath), fixture.directory.appendingPathComponent("keypath.kbd")] {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertTrue(text.contains(expected))
                XCTAssertFalse(text.contains("(macro left lsft)"))
            }
        }
    }

    func testAppSaveRechecksAliasFilesAtPublicationAndCommit() async throws {
        for atCommit in [false, true] {
            let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
            let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
            let file = directory.appendingPathComponent("AppKeymaps.json")
            let app = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "z"))])
            let edit = try await AppKeymapStore(fileURL: file).encodedKeymaps([app])
            func compete() {
                do { try edit.write(to: file, options: .atomic) } catch { XCTFail("Competing edit failed") }
            }
            if atCommit {
                manager.onRulesChanged = {
                    compete()
                    return ReloadResult(success: true, response: nil, errorMessage: nil)
                }
            } else {
                manager.configurationService.onWillStageConfigurationWrite = { _ in compete() }
            }
            let saved = await manager.saveCustomRule(CustomRule(input: "f13", action: .keystroke(key: "a")))
            XCTAssertFalse(saved)
            XCTAssertEqual(try Data(contentsOf: file), edit)
            XCTAssertFalse(manager.customRules.contains { $0.input == "f13" })
        }
    }

    func testEnsureNamedAlternateCannotSplitIntoSequence() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"), shiftedOutput: "left shift", isEnabled: false)])
        try await command(in: directory) { operation, config in
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "a")])
            _ = try await config.applyConfiguration()
        }
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules.first?.shiftedOutput, "lsft")
        let rendered = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertFalse(rendered.contains("(macro left lsft)"))
    }

    func testGlobalJournalsPreserveNewerCustomRules() throws {
        for scope in [RecoverableRuleWrite.Scope.rules, .packRules, .deviceRules] {
            for undo in [false, true] {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                let directory = fixture.directory
                var names = ["config": "keypath.kbd", "customRules": "CustomRules.json", "collections": "RuleCollections.json", "deviceTargetingManifest": "keypath-device-targeting.manifest"]
                if scope == .packRules { names["installedPacks"] = "installed-packs.json" }
                if scope == .deviceRules { names["deviceSelection"] = "DeviceSelection.json" }
                let files = names.mapValues { directory.appendingPathComponent($0) }
                let file = try XCTUnwrap(files["customRules"])
                let contents = names.mapValues { Data($0.utf8) }
                let manual = Data("newer".utf8)
                let prior = Data("previous".utf8)
                try prior.write(to: file)
                if undo {
                    let pending = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: scope)
                    XCTAssertThrowsError(try RecoverableRuleWrite.rollback(pending, beforeRestore: { url in
                        if url == file { try manual.write(to: file, options: .atomic) }
                    }))
                } else {
                    XCTAssertThrowsError(try RecoverableRuleWrite.stage(
                        files: files,
                        contents: contents,
                        directory: directory,
                        scope: scope,
                        expectedBefore: ["customRules": prior],
                        writeFile: { data, url in
                            if data == contents["customRules"] { try manual.write(to: file, options: .atomic) }
                            try DurableRuleFile.write(data, url)
                        }
                    ))
                }
                XCTAssertEqual(try Data(contentsOf: file), manual)
            }
        }
    }

    func testReapplyingLeaderKeepsActivatorAligned() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        var leader = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.leaderKey })
        leader.isEnabled = true
        leader.configuration.updateSelectedOutput("tab")
        leader.momentaryActivator = MomentaryActivator(input: "space", targetLayer: .navigation, sourceLayer: .base)
        try await fixture.collections.saveCollections([leader])
        try await fixture.rules.saveRules([CustomRule(input: "spc", action: .keystroke(key: "x"))])
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for _ in 0 ..< 2 {
            try await CLIConfigurationOperation.run(configDirectory: fixture.directory.path, operationGate: ConfigurationOperationGate(), preferenceDefaults: .init(defaults)) { operation in
                _ = try await ConfigFacade(operation: operation, reloadHandler: { true }).applyConfiguration()
            }
            let text = try String(contentsOf: fixture.directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
            XCTAssertTrue(text.contains(";; Input: tab"))
        }
    }

    func testAppJournalPreservesNewerInclude() throws {
        for undo in [false, true] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let names = ["config": "keypath.kbd", "appInclude": "keypath-apps.kbd", "appKeymaps": "AppKeymaps.json", "deviceTargetingManifest": "keypath-device-targeting.manifest"]
            let files = names.mapValues { directory.appendingPathComponent($0) }
            let file = try XCTUnwrap(files["appInclude"])
            let contents = names.mapValues { Data($0.utf8) }
            let manual = Data("newer".utf8)
            let prior = Data("previous".utf8)
            try prior.write(to: file)
            if undo {
                let pending = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .appKeymaps)
                XCTAssertThrowsError(try RecoverableRuleWrite.rollback(pending, beforeRestore: { url in
                    if url == file { try manual.write(to: file, options: .atomic) }
                }))
            } else {
                XCTAssertThrowsError(try RecoverableRuleWrite.stage(
                    files: files,
                    contents: contents,
                    directory: directory,
                    scope: .appKeymaps,
                    expectedBefore: ["appInclude": prior],
                    writeFile: { data, url in
                        if data == contents["appInclude"] { try manual.write(to: file, options: .atomic) }
                        try DurableRuleFile.write(data, url)
                    }
                ))
            }
            XCTAssertEqual(try Data(contentsOf: file), manual)
        }
    }

    func testOfflineDisablePreservesBrokenOutputForRepair() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let original = CustomRule(input: "f13", action: .keystroke(key: "quot"))
        try await fixture.rules.saveRules([original])
        let persisted = try await fixture.rules.loadForMutation()
        try await command(in: fixture.directory) { operation, _ in
            _ = try await operation.rules.disableRule(input: "f13", repairOnly: true)
        }
        var expected = try XCTUnwrap(persisted.first)
        expected.isEnabled = false
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules, [expected])
    }

    func testPasteCannotIntroduceLegacyTextMacro() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let assignment = try XCTUnwrap(KeyAssignment(rule: CustomRule(input: "a", action: .keystroke(key: "quot"))))
        let result = await manager.editAssignments(.paste(assignment, "f13"), layer: .base)
        XCTAssertFalse(result.saved)
        XCTAssertFalse(manager.customRules.contains { $0.input == "f13" })
    }

    func testBackupCannotReclaimAnAppKey() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
        let initial = CustomRule(input: "f13", action: .keystroke(key: "x"))
        let saved = await manager.saveCustomRule(initial)
        XCTAssertTrue(saved)
        let backups = ConfigBackupManager(configPath: manager.configurationService.configurationPath)
        XCTAssertTrue(backups.createPreEditBackup())
        let backup = try XCTUnwrap(backups.getAvailableBackups().first)
        await manager.removeCustomRule(id: initial.id)
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "y"))])]
        let store = AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json"))
        let service = manager.configurationService
        try await service.operationGate.withOperation { @MainActor permit in
            try await service.importKarabinerAppKeymaps(apps, store: store, mutationPermit: permit)
        }
        let result = await manager.restoreConfigurationBackup(backup)
        XCTAssertFalse(result.success)
        XCTAssertFalse(manager.customRules.contains { $0.input == "f13" })
    }

    func testEnableUnknownOutputCannotTypeItsName() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "quot"), isEnabled: false)])
        let file = directory.appendingPathComponent("CustomRules.json")
        let original = try Data(contentsOf: file)
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.rules.enableRule(input: "f13")
                XCTFail("Enabled an unknown output")
            } catch is EnsureValidationError {}
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }

    func testNestedNamedKeysNormalizeBeforeRendering() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let dance = MappingBehavior.tapOrTapDance(.tapDance(TapDanceBehavior(steps: [
            TapDanceStep(label: "one", action: .keystroke(key: "left shift")),
            TapDanceStep(label: "two", action: .keystroke(key: "esc"))
        ])))
        let json = try String(decoding: JSONEncoder().encode(dance), as: UTF8.self)
        try await command(in: directory) { operation, config in
            let args = ["f13", "a", "--behavior", json, "--quiet"]
            try await RuleAdd.parse(args + ["--dry-run"]).run(operation: operation)
            try await RuleAdd.parse(args).run(operation: operation)
            _ = try await config.applyConfiguration()
        }
        let rendered = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(rendered.contains("(tap-dance 200 (lsft esc))"))
    }

    func testEnableNamedOutputCannotSplitIntoSequence() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "left shift"), isEnabled: false)])
        try await command(in: directory) { operation, config in
            _ = try await operation.rules.enableRule(input: "f13")
            _ = try await config.applyConfiguration()
        }
        let rules = try await fixture.rules.loadForMutation()
        XCTAssertEqual(rules.first?.action, .keystroke(key: "lsft"))
        let rendered = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertFalse(rendered.contains("(macro left lsft)"))
    }

    func testShiftedTildeSurvivesCommand() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { operation, config in
            let args = ["f13", "a", "--shifted", "~", "--quiet"]
            try await RuleAdd.parse(args + ["--dry-run"]).run(operation: operation)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
            try await RuleAdd.parse(args).run(operation: operation)
            _ = try await config.applyConfiguration()
        }
        let saved = try await fixture.rules.loadForMutation()
        XCTAssertEqual(saved.first?.shiftedOutput, "~")
        let text = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(text.contains("(multi lsft grv)"))
    }

    func testLeaderChangeChecksPriorAppOwner() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "tab", action: .keystroke(key: "z"))])]
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        let previous = manager.preferencesService.leaderKeyPreference
        await manager.updateLeaderKey("tab")
        XCTAssertEqual(manager.preferencesService.leaderKeyPreference, previous)
    }

    func testUndoRejectsAnAppClaimMadeAfterRemoval() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
        let apps = [AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test", overrides: [AppKeyOverride(inputKey: "f13", action: .keystroke(key: "z"))])]
        let after = manager.snapshotRuleState()
        var before = after
        before.customRules.append(CustomRule(input: "f13", action: .keystroke(key: "a")))
        let undo = RuleCollectionsManager.RemapUndo(before: before, after: after, packsTurnedOff: [])
        try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).saveKeymaps(apps)
        try Data(AppConfigGenerator.generate(from: apps).utf8).write(to: directory.appendingPathComponent("keypath-apps.kbd"))
        let restored = await manager.undoRemap(undo)
        XCTAssertFalse(restored)
        XCTAssertFalse(manager.customRules.contains { $0.input == "f13" })
    }

    func testShiftedModifiedKeyIsOneShortcut() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { operation, config in
            let args = ["f13", "a", "--shifted", "C-left shift", "--quiet"]
            try await RuleAdd.parse(args + ["--dry-run"]).run(operation: operation)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
            try await RuleAdd.parse(args).run(operation: operation)
            _ = try await config.applyConfiguration()
        }
        let saved = try await fixture.rules.loadForMutation()
        XCTAssertEqual(saved.first?.shiftedOutput, "C-lsft")
        let text = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
        XCTAssertTrue(text.contains("(multi lctl lsft)"))
        XCTAssertFalse(text.contains("(macro C-left"))
    }

    func testMapperRejectsAnActiveAppOwnerBeforeChangingMemory() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let directory = URL(fileURLWithPath: manager.configurationService.configDirectory)
        let apps = directory.appendingPathComponent("AppKeymaps.json")
        let keymap = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Example", overrides: [AppKeyOverride(inputKey: "a", action: .keystroke(key: "b"))])
        try await AppKeymapStore(fileURL: apps).encodedKeymaps([keymap]).write(to: apps)
        manager.customRules = []
        manager.ruleCollections = []
        let saved = try await manager.configurationService.operationGate.withOperation(using: nil) { @MainActor permit in
            await manager.updateCustomRuleInMemory(CustomRule(input: "a", action: .keystroke(key: "x")), autoResolveConflicts: true, mutationPermit: permit)
        }
        XCTAssertFalse(saved)
        XCTAssertTrue(manager.customRules.isEmpty)
    }

    func testMalformedSelectorNeverEditsAValidChord() async throws {
        for remove in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await fixture.rules.saveRules([CustomRule(input: "a b", action: .keystroke(key: "z"))])
            let file = fixture.directory.appendingPathComponent("CustomRules.json")
            let original = try Data(contentsOf: file)
            try await command(in: fixture.directory) { operation, _ in
                do {
                    if remove { _ = try await operation.rules.removal(input: " a b ", dryRun: false, repairOnly: true) }
                    else { _ = try await operation.rules.disableRule(input: " a b ", repairOnly: true) }
                    XCTFail("Matched a different spelling")
                } catch is EnsureValidationError {}
                XCTAssertEqual(try Data(contentsOf: file), original)
            }
        }
    }

    func testAmbiguousCollectionReplacementLeavesBothOwnersIntact() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let collections = ["one", "two"].map { RuleCollection(name: "Work", summary: $0, category: .custom, mappings: []) }
        try await fixture.collections.saveCollections(collections)
        let file = fixture.directory.appendingPathComponent("RuleCollections.json")
        let original = try Data(contentsOf: file)
        let incoming = CLIExportedCollection(from: collections[0])
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.collections.importCollection(incoming, onConflict: .replace, dryRun: preview)
                    XCTFail("Replaced a nonunique name")
                } catch is AmbiguousCollectionMatch {}
                XCTAssertEqual(try Data(contentsOf: file), original)
            }
        }
    }

    func testOfflineRepairOnlyTargetsExactBrokenChord() async throws {
        for remove in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let broken = CustomRule(input: "a a b", action: .keystroke(key: "x"))
            let valid = CustomRule(input: "a b", action: .keystroke(key: "y"))
            try await fixture.rules.saveRules([valid, broken])
            try await command(in: fixture.directory) { operation, _ in
                if remove { _ = try await operation.rules.removal(input: "a a b", dryRun: false, repairOnly: true) }
                else { _ = try await operation.rules.disableRule(input: "a a b", repairOnly: true) }
            }
            let rules = try await fixture.rules.loadForMutation()
            XCTAssertEqual(rules.filter(\.isEnabled).map(\.id), [valid.id])
            XCTAssertEqual(rules.count, remove ? 1 : 2)
        }
    }

    func testStandaloneApplyCanRestoreProofOnlyForReproducibleKeyboard() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("keypath.kbd")
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let proof = try Data(contentsOf: fingerprint)
        try Data("stale".utf8).write(to: fingerprint)
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        XCTAssertEqual(try Data(contentsOf: fingerprint), proof)
        let hand = try Data(contentsOf: file) + Data("\n(defalias hand x)".utf8)
        try hand.write(to: file)
        try await command(in: directory) { _, config in
            do { _ = try await config.applyConfiguration(); XCTFail("Overwrote hand edits") }
            catch is EnsureValidationError {}
        }
        XCTAssertEqual(try Data(contentsOf: file), hand)
    }

    func testAdditionalValidationCanVetoAnOtherwiseValidSave() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.rules.addRule(input: "f13", action: .keystroke(key: "z"), validateCandidate: { rules in
                    XCTAssertEqual(rules.map(\.input), ["f13"])
                    throw EnsureValidationError(message: "additional veto")
                })
                XCTFail("Ignored additional validation")
            } catch let error as EnsureValidationError {
                XCTAssertTrue(error.localizedDescription.contains("additional veto"))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
    }

    func testCallerCannotReplaceHandwrittenFileProtection() async throws {
        for add in [false, true] {
            for preview in [false, true] {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                let directory = fixture.directory
                let keyboard = directory.appendingPathComponent("keypath.kbd")
                let manual = Data("(defsrc f13)(deflayer base x)".utf8)
                try manual.write(to: keyboard)
                try await command(in: directory) { operation, _ in
                    do {
                        if add {
                            _ = try await operation.rules.addRule(input: "f13", action: .keystroke(key: "z"),
                                                                  dryRun: preview, validateCandidate: { _ in })
                        } else {
                            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "z")],
                                                                       dryRun: preview, validateCandidate: { _ in })
                        }
                        XCTFail("Accepted protected edit, add=\(add) preview=\(preview)")
                    } catch let error as EnsureValidationError {
                        XCTAssertTrue(error.localizedDescription.contains("cannot safely reproduce keypath.kbd"))
                    }
                }
                XCTAssertEqual(try Data(contentsOf: keyboard), manual)
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
            }
        }
    }

    func testApplyingRemoveAndDisablePreservesHandwrittenConfigAndRules() async throws {
        for action in ["remove", "preview", "disable"] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let keyboard = directory.appendingPathComponent("keypath.kbd")
            let rules = directory.appendingPathComponent("CustomRules.json")
            let source = Data("(defsrc f13)(deflayer base x)".utf8)
            try source.write(to: keyboard)
            try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "z"))])
            let before = try Data(contentsOf: rules)
            try await command(in: directory) { operation, _ in
                let config = ConfigFacade(operation: operation, reloadHandler: {
                    XCTFail("A refused edit must not reload")
                    return true
                })
                let args = ["f13", "--apply", "--quiet"]
                do {
                    if action == "disable" {
                        try await RuleDisable.parse(args).run(operation: operation, config: config)
                    } else {
                        let preview = action == "preview" ? ["--dry-run"] : []
                        try await RuleRemove.parse(args + preview).run(operation: operation, config: config)
                    }
                    XCTFail("Accepted \(action) over handwritten content")
                } catch let code as ExitCode {
                    XCTAssertEqual(code.rawValue, CLIExitCode.validation.rawValue)
                }
            }
            XCTAssertEqual(try Data(contentsOf: keyboard), source)
            XCTAssertEqual(try Data(contentsOf: rules), before)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keypath-config.fingerprint").path))
        }
    }

    func testAppliedRepairRefusesUnreadableCollectionsInsteadOfGeneratingDefaults() async throws {
        for mode in ["remove", "preview", "disable"] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "a"))])
            let file = directory.appendingPathComponent("CustomRules.json")
            let old = try Data(contentsOf: file)
            let other = directory.appendingPathComponent("RuleCollections.json")
            let corrupt = Data("[{".utf8)
            try corrupt.write(to: other, options: .atomic)
            try await command(in: directory) { operation, _ in
                do {
                    if mode == "disable" {
                        _ = try await operation.rules.disableRule(input: "f13")
                    } else {
                        _ = try await operation.rules.removal(input: "f13", dryRun: mode == "preview")
                    }
                    XCTFail("Validated a repair by loading defaults over a broken collection file")
                } catch is EnsureValidationError {}
            }
            XCTAssertEqual(try Data(contentsOf: file), old)
            XCTAssertEqual(try Data(contentsOf: other), corrupt)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keypath.kbd").path))
        }
    }

    func testRepairCanRemoveOrDisableTheExtraOwnerAfterFailedGeneration() async throws {
        for remove in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let original = CustomRule(input: "eql", action: .keystroke(key: "z"))
            let collision = CustomRule(input: "=", action: .keystroke(key: "x"))
            try await fixture.rules.saveRules([original])
            try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
            try await fixture.rules.saveRules([original, collision])
            try await command(in: directory) { operation, config in
                let args = ["=", "--apply", "--quiet"]
                if remove {
                    try await RuleRemove.parse(args).run(operation: operation, config: config)
                } else {
                    try await RuleDisable.parse(args).run(operation: operation, config: config)
                }
            }
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertEqual(saved.filter(\.isEnabled).map(\.id), [original.id])
            XCTAssertEqual(saved.count, remove ? 1 : 2)
        }
    }

    func testAddAndEnsureRenderOneKeyForAnAliasWithSpaces() async throws {
        for add in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            try await command(in: directory) { operation, config in
                let args = ["f13", "left shift", "--quiet"]
                if add {
                    try await RuleAdd.parse(args).run(operation: operation)
                } else {
                    try await RuleEnsure.parse(args).run(operation: operation, config: config)
                }
                _ = try await config.applyConfiguration()
            }
            let generated = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
            XCTAssertFalse(generated.contains("(macro left lsft)"))
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertEqual(saved.first?.action, .keystroke(key: "lsft"))
        }
    }

    func testAddRefusesTokensThatWouldTypeTheirName() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await command(in: fixture.directory) { operation, _ in
            for key in ["quot", "kppl"] {
                let cmd = try RuleAdd.parse(["f13", key, "--quiet"])
                do {
                    try await cmd.run(operation: operation)
                    XCTFail("A key name would have been typed as text")
                } catch is ExitCode {}
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("CustomRules.json").path))
    }

    func testAddCanonicalizesTapHoldAndShiftKeysWithoutExpandingMacros() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await command(in: fixture.directory) { operation, _ in
            let simple = try RuleAdd.parse(["f13", "page up", "--shifted", "left shift", "--quiet"])
            let dual = try RuleAdd.parse(["f14", "--tap", "left shift", "--hold", "right option", "--quiet"])
            try await simple.run(operation: operation)
            try await dual.run(operation: operation)
        }
        let saved = try await fixture.rules.loadForMutation()
        XCTAssertEqual(saved.first?.action, .keystroke(key: "pgup"))
        XCTAssertEqual(saved.first?.shiftedOutput, "lsft")
        guard case let .dualRole(dual) = saved.last?.behavior else { return XCTFail("Missing hold") }
        XCTAssertEqual(dual.tapAction, .keystroke(key: "lsft"))
        XCTAssertEqual(dual.holdAction, .keystroke(key: "ralt"))
    }

    func testWriterArrivingAtTheFinalRenameKeepsItsOwnBytes() async throws {
        for present in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let file = directory.appendingPathComponent("CustomRules.json")
            if present { try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "x"))]) }
            let other = Data("[ ]".utf8)
            let store = CustomRulesStore(fileURL: file, willPublish: { try other.write(to: file, options: .atomic) })
            let facade = RulesFacade(store: store, gate: ConfigurationOperationGate())
            do {
                _ = try await facade.addSimpleRemap(input: "f15", output: "y")
                XCTFail("Overwrote a competing writer")
            } catch is EnsureValidationError {}
            XCTAssertEqual(try Data(contentsOf: file), other)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".CustomRules.") }, [])
        }
    }

    func testCompetingOwnerArrivingAtPublicationLeavesBothSourcesIntact() async throws {
        for present in [false, true] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let file = directory.appendingPathComponent("CustomRules.json")
            if present { try await fixture.rules.saveRules([CustomRule(input: "f13", action: .keystroke(key: "x"))]) }
            let previous = try? Data(contentsOf: file)
            let apps = directory.appendingPathComponent("AppKeymaps.json")
            let keymap = AppKeymap(bundleIdentifier: "test.\(UUID().uuidString)", displayName: "Test App",
                                   overrides: [AppKeyOverride(inputKey: "f15", action: .keystroke(key: "x"))])
            let data = try await AppKeymapStore(fileURL: apps).encodedKeymaps([keymap])
            let store = CustomRulesStore(fileURL: file, willPublish: { try data.write(to: apps, options: .atomic) })
            let facade = RulesFacade(store: store, collectionLoader: { [] }, gate: ConfigurationOperationGate())
            do {
                _ = try await facade.addSimpleRemap(input: "f15", output: "y")
                XCTFail("Published a conflicting rule after its owners changed")
            } catch is EnsureValidationError {}
            XCTAssertEqual(try? Data(contentsOf: file), previous)
            XCTAssertEqual(try Data(contentsOf: apps), data)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".CustomRules.") }, [])
        }
    }

    func testMalformedSelectorsCannotSelectOrMutateAnotherRule() async throws {
        for (selector, input) in [("a a b", "a b"), ("a b A", "a b"), ("b ralt rightalt", "ralt b"),
                                  ("a typo)", "a rpar"), ("typo)", "rpar"), ("typo(", "lpar")]
        {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let rule = CustomRule(input: input, action: .keystroke(key: "x"))
            XCTAssertTrue(RuleBook([rule]).resolve(selector).matches.isEmpty)
            let file = fixture.directory.appendingPathComponent("CustomRules.json")
            let facade = RulesFacade(store: fixture.rules, gate: ConfigurationOperationGate())
            for verb in ["remove", "disable", "enable"] {
                var original = rule
                original.isEnabled = verb != "enable"
                try await fixture.rules.saveRules([original])
                let previous = try Data(contentsOf: file)
                do {
                    switch verb {
                    case "enable": _ = try await facade.enableRule(input: selector)
                    case "disable": _ = try await facade.disableRule(input: selector)
                    default: _ = try await facade.removeRemap(input: selector)
                    }
                    XCTFail("Accepted malformed selector \(selector)")
                } catch is EnsureValidationError {}
                XCTAssertEqual(try Data(contentsOf: file), previous)
            }
        }
    }

    func testMergeCannotDropARequestedShiftActionInPreviewOrCommit() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("CustomRules.json")
        let action = KeyAction.keystroke(key: "y")
        let hold = MappingBehavior.dualRole(DualRoleBehavior(tapAction: action, holdAction: .keystroke(key: "lsft"), tapTimeout: 200))
        try await fixture.rules.saveRules([CustomRule(input: "f13", action: action, behavior: hold)])
        let original = try Data(contentsOf: file)
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false] {
                do {
                    _ = try await operation.rules.addRule(input: "f13", action: .keystroke(key: "z"), shiftedOutput: "x",
                                                          onConflict: .merge, dryRun: preview)
                    XCTFail("Merged a tap-hold while dropping the requested Shift action")
                } catch is EnsureValidationError {}
                XCTAssertEqual(try Data(contentsOf: file), original)
            }
        }
    }

    func testEnableAndAddCannotDiscardShiftOutput() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let action = KeyAction.keystroke(key: "x")
        let hold = MappingBehavior.dualRole(DualRoleBehavior(tapAction: action, holdAction: .keystroke(key: "lsft"), tapTimeout: 200))
        let rule = CustomRule(input: "f13", action: action, shiftedOutput: "y", isEnabled: false, behavior: hold)
        try await fixture.rules.saveRules([rule])
        let file = fixture.directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        try await command(in: fixture.directory) { operation, _ in
            do {
                _ = try await operation.rules.enableRule(input: "f13")
                XCTFail("Enabled a binding whose Shift override would disappear")
            } catch is EnsureValidationError {}
            do {
                _ = try await operation.rules.addRule(input: "f14", action: action, behavior: hold, shiftedOutput: "y")
                XCTFail("Created a binding whose Shift override would disappear")
            } catch is EnsureValidationError {}
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testRepairOfLegacyManagedFileCanBeAppliedByANewCommand() async throws {
        for remove in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            try await command(in: directory) { operation, config in
                _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
                _ = try await config.applyConfiguration()
            }
            let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
            try FileManager.default.removeItem(at: fingerprint)
            let file = directory.appendingPathComponent("keypath.kbd")
            let before = try Data(contentsOf: file)
            try await command(in: directory) { operation, _ in
                if remove {
                    _ = try await operation.rules.removal(input: "f13", dryRun: false, repairOnly: true)
                } else {
                    _ = try await operation.rules.disableRule(input: "f13", repairOnly: true)
                }
            }
            XCTAssertEqual(try Data(contentsOf: file), before)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fingerprint.path))
            try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
            XCTAssertNotEqual(try Data(contentsOf: file), before)
        }
    }

    func testLayoutChangeAfterValidationStopsApply() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await command(in: fixture.directory) { operation, config in
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
            let preferences = try XCTUnwrap(operation.preferenceDefaults)
            preferences.value.set("ansi", forKey: LayoutPreferences.layoutIdKey)
            do {
                _ = try await config.applyConfiguration()
                XCTFail("Applied with a changed physical layout")
            } catch is KeyPathError {}
        }
    }

    func testFailedRollbackPreservesOriginalAndReportsRecovery() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("CustomRules.json")
        let original = Data("[]".utf8)
        try original.write(to: file)
        let competing = Data("[ ]".utf8)
        let store = CustomRulesStore(fileURL: file, willPublish: {
            try Data("[]".utf8).write(to: directory.appendingPathComponent("AppKeymaps.json"))
        }, willRollback: {
            try? competing.write(to: file, options: .atomic)
        })
        do {
            _ = try await RulesFacade(store: store, gate: ConfigurationOperationGate()).addSimpleRemap(input: "f13", output: "x")
            XCTFail("Accepted a competing edit")
        } catch let error as EnsureValidationError {
            XCTFail("Misreported failed recovery as a validation rejection: \(error)")
        } catch let error as RuleSaveRecoveryError {
            let response = CLIError.ruleEdit(error)
            XCTAssertEqual(response.code, .conflict)
            XCTAssertTrue(response.message.contains("rollback"))
            XCTAssertFalse(response.hint?.contains("Nothing was written") == true)
        }
        XCTAssertEqual(try Data(contentsOf: file), competing)
        let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(".CustomRules.") })
        XCTAssertEqual(try Data(contentsOf: saved), original)
    }

    func testManagedApplyStagesProofWithKeyboardAndRollsBothBack() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("keypath.kbd")
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let old = try Data(contentsOf: file)
        let proof = try Data(contentsOf: fingerprint)
        try await command(in: directory) { operation, config in
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
            await MainActor.run {
                operation.service.onDidStageConfigurationWrite = {
                    do {
                        let staged = try String(contentsOf: file, encoding: .utf8)
                        let expected = Data(KanataConfiguration.managedFingerprint(staged).utf8)
                        XCTAssertNotEqual(expected, proof)
                        XCTAssertEqual(try Data(contentsOf: fingerprint), expected)
                        try Data("[]".utf8).write(to: directory.appendingPathComponent("AppKeymaps.json"))
                    } catch { XCTFail(error.localizedDescription) }
                }
            }
            do {
                _ = try await config.applyConfiguration()
                XCTFail("Committed a stale candidate")
            } catch is KeyPathError {}
        }
        XCTAssertEqual(try Data(contentsOf: file), old)
        XCTAssertEqual(try Data(contentsOf: fingerprint), proof)
    }

    func testAppAndCLIRejectTheSameGroupedChord() async throws {
        var group = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.chordGroups })
        group.isEnabled = true
        group.configuration = .chordGroups(.benVallackPreset)
        let chord = CustomRule(input: "s d", action: .keystroke(key: "x"))
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        manager.ruleCollections = [group]
        manager.customRules = []
        XCTAssertEqual(manager.conflictInfo(for: chord)?.keys, ["d s"])
        XCTAssertFalse(AdmissionEngine.mappingConflicts(in: [group] + [chord].asRuleCollections()).isEmpty)
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([group])
        try await command(in: fixture.directory) { operation, _ in
            do {
                _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "s d", output: "x")])
                XCTFail("Allowed two owners of S+D")
            } catch is CLICollectionConflictError {}
        }
    }

    func testJSONAndPositionalShortcutsMatchEnsure() async throws {
        for args in [["f13", "M-right"], ["f13", "--action", #"{"keystroke":{"key":"M-right"}}"#]] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            try await command(in: fixture.directory) { operation, _ in
                try await RuleAdd.parse(args + ["--quiet"]).run(operation: operation)
                _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f14", output: "M-right")])
            }
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertEqual(saved.map(\.action), [.keystroke(key: "M-right"), .keystroke(key: "M-right")])
        }
    }

    func testCompetingCollectionEditAtPublicationWins() async throws {
        for existing in [false, true] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let file = fixture.directory.appendingPathComponent("RuleCollections.json")
            if existing { try Data("[]".utf8).write(to: file) }
            let other = Data("[  ]".utf8)
            let store = RuleCollectionStore(fileURL: file, willPublish: { try other.write(to: file, options: .atomic) })
            do {
                _ = try await CollectionsFacade(store: store).createCollection(name: "Lost race", category: "custom", summary: nil)
                XCTFail("Collection publication lost a competing edit")
            } catch {
                XCTAssertEqual(try Data(contentsOf: file), other)
            }
            XCTAssertEqual(try Data(contentsOf: file), other)
        }
    }

    func testMismatchedFingerprintStopsAnEditBeforeTheOldSourceIsLost() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        let stale = Data("older proof".utf8)
        try stale.write(to: fingerprint, options: .atomic)
        for preview in [true, false] {
            try await command(in: directory) { operation, _ in
                do {
                    _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")], dryRun: preview)
                    XCTFail("Admitted an edit despite a stale fingerprint")
                } catch is EnsureValidationError {}
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
            XCTAssertEqual(try Data(contentsOf: fingerprint), stale)
        }
    }

    func testReproducibleLegacyKeyboardWithPersonalSequencesCanPreviewAndApply() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("keypath.kbd")
        let manual = "(defvirtualkeys personal f3)\n(defseq personal (b c))"
        try manual.write(to: file, atomically: true, encoding: .utf8)
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        try FileManager.default.removeItem(at: fingerprint)
        let before = try Data(contentsOf: file)
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration(dryRun: true) }
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fingerprint.path))
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).hasSuffix(manual))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fingerprint.path))
    }

    func testCollectionWriterRefusesPendingRecoveryEvenWithAFingerprint() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        let managed = try Data(contentsOf: fingerprint)
        let files = [
            "config": directory.appendingPathComponent("keypath.kbd"),
            "collections": directory.appendingPathComponent("RuleCollections.json"),
            "customRules": directory.appendingPathComponent("CustomRules.json"),
            "deviceTargetingManifest": directory.appendingPathComponent("keypath-device-targeting.manifest")
        ]
        let contents = files.mapValues { _ in Data("[]".utf8) }
        let pending = try RecoverableRuleWrite.stage(files: files, contents: contents, directory: directory, scope: .rules)
        let journal = RecoverableRuleWrite.journalURL(directory)
        let before = try Data(contentsOf: journal)
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.collections.createCollection(name: "Unexpected", category: "custom", summary: nil)
                XCTFail("Replaced a pending collection store")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("recovery"))
            }
        }
        XCTAssertEqual(try Data(contentsOf: fingerprint), managed)
        XCTAssertEqual(try Data(contentsOf: journal), before)
        for (key, url) in files {
            XCTAssertEqual(try Data(contentsOf: url), contents[key])
        }
        try RecoverableRuleWrite.rollback(pending)
    }

    func testDeletingCollectionPreservesLegacyProofForSeparateApply() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let item = RuleCollection(id: UUID(), name: "F13", summary: "", category: .custom,
                                  mappings: [KeyMapping(input: "f13", action: .keystroke(key: "x"))],
                                  isEnabled: true, isSystemDefault: false, icon: "keyboard", targetLayer: .base)
        try await RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")).saveCollections([item])
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        try FileManager.default.removeItem(at: fingerprint)
        let keyboard = directory.appendingPathComponent("keypath.kbd")
        let original = try Data(contentsOf: keyboard)
        try await command(in: directory) { operation, _ in
            let missing = try await operation.collections.deleteCollection(nameOrId: "absent")
            XCTAssertFalse(missing)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fingerprint.path))
            let removed = try await operation.collections.deleteCollection(nameOrId: "F13")
            XCTAssertTrue(removed)
        }
        XCTAssertEqual(try Data(contentsOf: keyboard), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fingerprint.path))
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        XCTAssertNotEqual(try Data(contentsOf: keyboard), original)
    }

    func testJSONKeystrokeCannotTurnUnknownNameIntoText() async throws {
        for args in [["f13", "quot"], ["f13", "--action", #"{"keystroke":{"key":"quot"}}"#]] {
            for preview in [true, false] {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                try await command(in: fixture.directory) { operation, _ in
                    let cmd = try RuleAdd.parse(args + ["--quiet"] + (preview ? ["--dry-run"] : []))
                    do {
                        try await cmd.run(operation: operation)
                        XCTFail("Accepted text in place of a key")
                    } catch is ExitCode {}
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("CustomRules.json").path))
            }
        }
    }

    func testLegacyFingerprintIsNotWrittenWhenACompetingEditWins() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        try await command(in: directory) { _, config in _ = try await config.applyConfiguration() }
        let fingerprint = directory.appendingPathComponent("keypath-config.fingerprint")
        try FileManager.default.removeItem(at: fingerprint)
        let other = directory.appendingPathComponent("AppKeymaps.json")
        try await command(in: directory) { operation, _ in
            do {
                _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")]) { _ in
                    try Data("[]".utf8).write(to: other, options: .atomic)
                }
                XCTFail("A competing edit must prevent the save")
            } catch is EnsureValidationError {}
        }
        XCTAssertEqual(try Data(contentsOf: other), Data("[]".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fingerprint.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
    }

    func testValidatedApplyRejectsChangesToEveryRuleSource() async throws {
        for name in ["CustomRules.json", "RuleCollections.json", "AppKeymaps.json", "keypath-apps.kbd", "DeviceSelection.json"] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let file = directory.appendingPathComponent(name)
            let keyboard = directory.appendingPathComponent("keypath.kbd")
            try await command(in: directory) { operation, config in
                _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
                let edit = Data((name.hasSuffix(".kbd") ? ";; external edit" : "[]").utf8)
                try edit.write(to: file, options: .atomic)
                do {
                    _ = try await config.applyConfiguration()
                    XCTFail("Reloaded an unvalidated revision of \(name)")
                } catch is KeyPathError {}
                XCTAssertEqual(try Data(contentsOf: file), edit)
                XCTAssertFalse(FileManager.default.fileExists(atPath: keyboard.path), name)
            }
        }
    }

    func testMapperAndCLIBothRefuseAnEditThatHidesShift() async throws {
        let manager = try RuleCollectionsManagerTestFixture.makeManager(testCase: self)
        let action = KeyAction.keystroke(key: "x")
        let hold = MappingBehavior.dualRole(DualRoleBehavior(tapAction: action, holdAction: .keystroke(key: "lsft"), tapTimeout: 200))
        let rule = CustomRule(input: "f13", action: action, shiftedOutput: "y", behavior: hold)
        XCTAssertNotNil(manager.reviewAdmission(forProposed: rule).refusal)
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        for args in [["--dry-run"], []] {
            let cmd = try RuleAdd.parse(["f13", "--tap", "x", "--hold", "lsft", "--shifted", "y", "--quiet"] + args)
            try await command(in: directory) { operation, _ in
                do {
                    try await cmd.run(operation: operation)
                    XCTFail("The CLI accepted an edit that hides Shift")
                } catch let code as ExitCode {
                    XCTAssertEqual(code.rawValue, CLIExitCode.validation.rawValue)
                }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("CustomRules.json").path))
    }

    func testLegacyHyperShiftRemainsReadableButCannotBeActivated() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let rule = CustomRule(input: "caps", action: .hyper, shiftedOutput: "~", isEnabled: false)
        try await fixture.rules.saveRules([rule])
        let file = fixture.directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        try await command(in: fixture.directory) { operation, _ in
            let shown = await operation.rules.showRule(input: "caps")
            XCTAssertEqual(shown?.action, .hyper)
            do {
                _ = try await operation.rules.enableRule(input: "caps")
                XCTFail("Hyper cannot be represented by a Shift fork")
            } catch is EnsureValidationError {}
        }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testCLIRemovalPreviewAndCommitPreserveAliasAndOtherLayer() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let nav = CustomRule(title: "Nav", input: "=", action: .keystroke(key: "z"), targetLayer: .navigation)
        let alias = CustomRule(title: "Active", input: "eql", action: .keystroke(key: "x"))
        let own = CustomRule(title: "Inactive", input: "=", action: .keystroke(key: "y"), isEnabled: false)
        let rules = [nav, alias, own]
        try await fixture.rules.saveRules(rules)
        let file = fixture.directory.appendingPathComponent("CustomRules.json")
        let before = try Data(contentsOf: file)
        try await command(in: fixture.directory) { operation, _ in
            let preview = try await operation.rules.previewRemoval(input: "=")
            XCTAssertEqual(preview?.title, own.title)
            XCTAssertEqual(try Data(contentsOf: file), before)
            let removed = try await operation.rules.removeRemap(input: "=")
            XCTAssertTrue(removed)
        }
        let saved = try await fixture.rules.loadForMutation()
        XCTAssertEqual(saved.map(\.id), [nav.id, alias.id])
    }

    func testStandaloneApplyPreservesHandwrittenKeyboard() async throws {
        for preview in [true, false] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            let file = directory.appendingPathComponent("keypath.kbd")
            let original = Data("(defsrc f13)(deflayer base x)".utf8)
            try original.write(to: file)
            try await command(in: directory) { operation, _ in
                let config = ConfigFacade(operation: operation, reloadHandler: {
                    XCTFail("Reloaded over a handwritten mapping")
                    return true
                })
                do {
                    _ = try await config.applyConfiguration(dryRun: preview)
                    XCTFail("Standalone apply accepted a handwritten mapping")
                } catch {
                    XCTAssertTrue(error.localizedDescription.contains("cannot safely reproduce keypath.kbd"))
                }
            }
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keypath-config.fingerprint").path))
        }
    }

    func testJSONAndPositionalModifierGenerateTheSameSingleKey() async throws {
        for args in [["f13", "left shift"], ["f13", "--action", #"{"keystroke":{"key":"left shift"}}"#]] {
            let fixture = try CLIStoreFixture()
            defer { try? fixture.remove() }
            let directory = fixture.directory
            try await command(in: directory) { operation, config in
                let cmd = try RuleAdd.parse(args + ["--quiet"])
                try await cmd.run(operation: operation)
                _ = try await config.applyConfiguration()
            }
            let saved = try await fixture.rules.loadForMutation()
            XCTAssertEqual(saved.first?.action, .keystroke(key: "lsft"))
            let content = try String(contentsOf: directory.appendingPathComponent("keypath.kbd"), encoding: .utf8)
            XCTAssertFalse(content.contains("(macro left lsft)"))
        }
    }

    func testChangesToIncludeDuringStagingOrPublicationNeverReachReload() async throws {
        for edited in [false, true] {
            for duringStage in [true, false] {
                let fixture = try CLIStoreFixture()
                defer { try? fixture.remove() }
                let directory = fixture.directory
                let file = directory.appendingPathComponent("keypath-apps.kbd")
                let main = directory.appendingPathComponent("keypath.kbd")
                let other = Data(";; independent edit".utf8)
                try await command(in: directory) { operation, _ in
                    let config = ConfigFacade(operation: operation, reloadHandler: {
                        XCTFail("Reloaded a different include from the one validated")
                        return true
                    })
                    if edited { _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")]) }
                    let change: @Sendable () -> Void = {
                        do { try other.write(to: file, options: .atomic) }
                        catch { XCTFail(error.localizedDescription) }
                    }
                    await MainActor.run {
                        if duringStage {
                            operation.service.onDidStageConfigurationWrite = change
                        } else {
                            _ = operation.service.observe { _ in change() }
                        }
                    }
                    do {
                        _ = try await config.applyConfiguration()
                        XCTFail("Accepted a changed include")
                    } catch is KeyPathError {}
                }
                XCTAssertEqual(try Data(contentsOf: file), other)
                XCTAssertEqual(FileManager.default.fileExists(atPath: main.path), !duringStage)
            }
        }
    }

    func testShiftCannotTurnAStructuredActionIntoAMacro() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let file = fixture.directory.appendingPathComponent("CustomRules.json")
        let action = #"(push-msg "system:spotlight")"#
        XCTAssertTrue(CustomRuleValidator.isSystemActionOutput(action))
        let bad = CustomRule(input: "f13", action: .keystroke(key: "y"), shiftedOutput: action)
        XCTAssertThrowsError(try RuleBook.validateOutput(bad))
        let reversed = CustomRule(input: "f13", action: .keystroke(key: action), shiftedOutput: "y")
        XCTAssertThrowsError(try RuleBook.validateOutput(reversed))
        try await command(in: fixture.directory) { operation, _ in
            for preview in [true, false] {
                for (base, shift) in [("y", action), (action, "y")] {
                    let args = ["f13", base, "--shifted", shift, "--quiet"] + (preview ? ["--dry-run"] : [])
                    let cmd = try RuleAdd.parse(args)
                    do {
                        try await cmd.run(operation: operation)
                        XCTFail("Silently rewrote the Shift action")
                    } catch is ExitCode {}
                    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                }
            }
        }
    }

    func testEditAfterGenerationCannotReplaceOrReloadRules() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        let directory = fixture.directory
        let file = directory.appendingPathComponent("CustomRules.json")
        try await command(in: directory) { operation, _ in
            let config = ConfigFacade(operation: operation, reloadHandler: {
                XCTFail("Must not reload a stale candidate")
                return true
            })
            _ = try await operation.rules.ensureRemaps([EnsureSpec(input: "f13", output: "x")])
            await MainActor.run {
                operation.service.onWillStageConfigurationWrite = { _ in
                    do { try Data("[]".utf8).write(to: file, options: .atomic) }
                    catch { XCTFail(error.localizedDescription) }
                }
            }
            do {
                _ = try await config.applyConfiguration()
                XCTFail("Applied stale rules after generation")
            } catch is KeyPathError {}
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("[]".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keypath.kbd").path))
    }
}
