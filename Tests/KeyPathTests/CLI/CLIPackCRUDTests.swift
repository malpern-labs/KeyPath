@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class CLIPackCRUDTests: XCTestCase {
    private var facade: PacksFacade!
    private var tempDir: URL!
    private var installedPacks: InstalledPackTracker!

    private let testPackSlug = "chord-groups"
    private let testPackID = "com.keypath.pack.chord-groups"
    private let testPackName = "Chord Groups"

    override func setUp() async throws {
        try await super.setUp()

        // Keep the pack records, rule stores, and generated configuration
        // together so concurrent tests cannot read or restore each other's state.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-pack-crud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir

        let collectionStore = RuleCollectionStore(
            fileURL: dir.appendingPathComponent("RuleCollections.json")
        )
        let customStore = CustomRulesStore(
            fileURL: dir.appendingPathComponent("CustomRules.json")
        )
        installedPacks = InstalledPackTracker(fileURL: dir.appendingPathComponent("installed-packs.json"))
        facade = PacksFacade(installedPackTracker: installedPacks) {
            RuleCollectionsManager(
                ruleCollectionStore: collectionStore,
                customRulesStore: customStore,
                configurationService: ConfigurationService(configDirectory: dir.path)
            )
        }
    }

    /// `pack list` called the pack off, and `pack uninstall` did nothing, until someone opened its page in the app.
    func testAPackWhoseRulesAreOnIsOnAndCanBeTurnedOff() async throws {
        let pack = PackRegistry.capsLockToEscape
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        try await store.saveCollections(RuleCollectionCatalog().defaultCollections().map {
            var collection = $0
            if collection.id == pack.associatedCollectionID { collection.isEnabled = true }
            return collection
        })

        let listed = await facade.listPacks().first { $0.id == pack.id }
        XCTAssertEqual(listed?.isInstalled, true)
        let shown = try await facade.showPack(nameOrId: pack.id)
        XCTAssertEqual(shown?.isInstalled, true)
        let preview = try await facade.uninstallPack(nameOrId: pack.id, dryRun: true)
        XCTAssertEqual(preview.action, "would-uninstall")
        let recorded = await installedPacks.isInstalled(packID: pack.id)
        XCTAssertFalse(recorded, "Looking and previewing save nothing")

        let removed = try await facade.uninstallPack(nameOrId: pack.id)
        XCTAssertEqual(removed.action, "uninstalled")
        let saved = await store.loadCollections().first { $0.id == pack.associatedCollectionID }
        XCTAssertEqual(saved?.isEnabled, false)
        let after = await facade.listPacks().first { $0.id == pack.id }
        XCTAssertEqual(after?.isInstalled, false)
    }

    /// A new process with these packs' rules on, and a list of installed packs it can't read.
    private func damageTheList(rulesOn packs: [Pack]) async throws -> RuleCollectionStore {
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        try await store.saveCollections(RuleCollectionCatalog().defaultCollections().map { collection in
            var collection = collection
            if packs.contains(where: { $0.associatedCollectionID == collection.id }) { collection.isEnabled = true }
            return collection
        })
        try Data("damaged".utf8).write(to: tempDir.appendingPathComponent("installed-packs.json"))
        return store
    }

    /// The command line says what the app says: what the pack replaced went with the damaged list.
    func testTurningAPackOffWithADamagedListSaysItsOldSettingsAreLost() async throws {
        let pack = PackRegistry.vallackSystem
        let store = try await damageTheList(rulesOn: [pack])
        let preview = try await facade.uninstallPack(nameOrId: pack.id, dryRun: true)
        XCTAssertEqual(preview.warnings, [PackInstaller.lostSettingsNotice(pack)])
        let removed = try await facade.uninstallPack(nameOrId: pack.id)
        XCTAssertEqual(removed.action, "uninstalled")
        XCTAssertEqual(removed.warnings, [PackInstaller.lostSettingsNotice(pack)])
        let saved = await store.loadCollections().first { $0.id == pack.associatedCollectionID }
        XCTAssertEqual(saved?.isEnabled, false)
    }

    /// No records is not the same as nothing installed.
    func testADamagedListIsNeverTakenToMeanNotInstalled() async throws {
        _ = try await damageTheList(rulesOn: [])
        for pack in [PackRegistry.keystrokeHistory, PackRegistry.homeRowMods] {
            do {
                let result = try await facade.uninstallPack(nameOrId: pack.id)
                XCTFail("\(pack.name): \(result.action)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("damaged"), "\(error)")
            }
        }
    }

    /// The rules say that Home Row Navigation System is on when the list can't.
    func testADamagedListStillProtectsARuleAnotherPackManages() async throws {
        let store = try await damageTheList(rulesOn: [PackRegistry.vallackSystem, PackRegistry.homeRowMods])
        do {
            _ = try await facade.uninstallPack(nameOrId: PackRegistry.homeRowMods.id)
            XCTFail("It was turned off.")
        } catch is PackManagedCollectionError {}
        let saved = await store.loadCollections().first { $0.id == PackRegistry.homeRowMods.associatedCollectionID }
        XCTAssertEqual(saved?.isEnabled, true)
    }

    /// Ben Vallack Nav turns Home Row Mods on and needs it.
    func testAPackThatAnotherPackManagesIsNotTurnedOffOrChanged() async throws {
        let child = PackRegistry.homeRowMods
        try await installedPacks.upsert(InstalledPackRecord(packID: PackRegistry.vallackSystem.id, version: "1"))
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        try await store.saveCollections(RuleCollectionCatalog().defaultCollections().map {
            var collection = $0
            if collection.id == child.associatedCollectionID { collection.isEnabled = true }
            return collection
        })
        let listed = await facade.listPacks().first { $0.id == child.id }
        XCTAssertEqual(listed?.isInstalled, false)
        do {
            _ = try await facade.uninstallPack(nameOrId: child.id)
            XCTFail("Turned off rules that another pack needs")
        } catch is PackManagedCollectionError {}
        do {
            _ = try await facade.configurePack(nameOrId: child.id, settingValues: ["holdTimeout": 250])
            XCTFail("Changed rules that another pack manages")
        } catch is PackManagedCollectionError {}
        let saved = await store.loadCollections().first { $0.id == child.associatedCollectionID }
        XCTAssertEqual(saved?.isEnabled, true)
    }

    /// Its record stays because it holds the settings to put back, so it can still be uninstalled.
    func testAPackWithItsRulesOffIsOffAndCanStillBeUninstalled() async throws {
        let pack = PackRegistry.vallackSystem
        try await installedPacks.upsert(InstalledPackRecord(packID: pack.id, version: "1"))
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        try await store.saveCollections(RuleCollectionCatalog().defaultCollections().map {
            var collection = $0
            if collection.id == pack.associatedCollectionID { collection.isEnabled = false }
            return collection
        })
        let listed = await facade.listPacks().first { $0.id == pack.id }
        XCTAssertEqual(listed?.isInstalled, false)
        let again = try await facade.installPack(nameOrId: pack.id)
        XCTAssertEqual(again.action, "already-installed")
        XCTAssertFalse(again.warnings.isEmpty, "Says how to turn it on")
        let preview = try await facade.uninstallPack(nameOrId: pack.id, keepSettings: true, dryRun: true)
        XCTAssertEqual(preview.action, "would-uninstall")
    }

    func testListingPacksLeavesADamagedRulesFileAlone() async throws {
        try Data("[{\"name\": \"broken\"}]".utf8).write(to: tempDir.appendingPathComponent("RuleCollections.json"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: tempDir.path)
        let listed = await facade.listPacks()
        XCTAssertFalse(listed.contains(where: \.isInstalled))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: tempDir.path), before)
    }

    func testShowReadsCatalogTimingWithoutRewritingInstallRecord() async throws {
        let pack = PackRegistry.homeRowMods
        _ = try await facade.installPack(nameOrId: pack.id, settingValues: ["holdTimeout": 200])
        let url = tempDir.appendingPathComponent("RuleCollections.json")
        let store = RuleCollectionStore(fileURL: url)
        var collections = try await store.loadForMutation()
        let index = try XCTUnwrap(collections.firstIndex { $0.id == pack.associatedCollectionID })
        guard case var .homeRowMods(config) = collections[index].configuration else {
            return XCTFail("Missing installed Home Row Mods configuration")
        }
        XCTAssertEqual(config.timing.holdDelay, 200)
        config.timing.holdDelay = 160
        collections[index].configuration = .homeRowMods(config)
        try await store.saveCollections(collections)

        let detail = try await facade.showPack(nameOrId: "home-row-mods")
        XCTAssertEqual(detail?.quickSettingValues["holdTimeout"], 160)
        let record = await installedPacks.record(for: pack.id)
        XCTAssertEqual(record?.quickSettingValues["holdTimeout"], 200)

        collections[index].configuration = .list
        try await store.saveCollections(collections)
        do {
            _ = try await facade.showPack(nameOrId: pack.id)
            XCTFail("Expected a decoding error for a mismatched collection")
        } catch is DecodingError {}
        collections[index].configuration = .homeRowMods(config)
        try await store.saveCollections(collections)

        let parent = PackRegistry.vallackSystem
        try await installedPacks.upsert(InstalledPackRecord(packID: parent.id, version: parent.version))
        let managed = try await facade.showPack(nameOrId: pack.id)
        XCTAssertEqual(managed?.quickSettingValues["holdTimeout"], 200)
    }

    func testShowWithMissingOrCorruptCollectionFile() async throws {
        let pack = PackRegistry.homeRowMods
        try await installedPacks.upsert(InstalledPackRecord(packID: pack.id, version: pack.version, quickSettingValues: ["holdTimeout": 200]))
        let fallback = try await facade.showPack(nameOrId: pack.id)
        XCTAssertEqual(fallback?.quickSettingValues["holdTimeout"], 200)
        let url = tempDir.appendingPathComponent("RuleCollections.json")
        let invalid = Data("{".utf8)
        try invalid.write(to: url)
        do {
            _ = try await facade.showPack(nameOrId: pack.id)
            XCTFail("Expected a decoding error")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: url), invalid)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    func testInstallHydratesSourcesAfterThePreviousWriterCommits() async throws {
        try await ensureUninstalled(testPackID)
        let directory = try XCTUnwrap(tempDir)
        let facade = try XCTUnwrap(facade)
        let gate = ConfigurationOperationGate(configurationDirectory: directory)
        let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
        let entered = expectation(description: "previous writer admitted")
        let earlyInstall = expectation(description: "install waits")
        earlyInstall.isInverted = true
        let phase = AdmissionPhase()
        var resume: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            try await gate.withOperation { @MainActor _ in
                await withCheckedContinuation { continuation in
                    resume = continuation
                    entered.fulfill()
                }
                try await store.saveRules([CustomRule(input: "f13", action: .keystroke(key: "f14"))])
            }
        }
        await fulfillment(of: [entered], timeout: hangLimit)
        let install = Task { @MainActor in
            let result = try await facade.installPack(nameOrId: testPackSlug)
            if phase.waiting { earlyInstall.fulfill() }
            return result
        }
        await fulfillment(of: [earlyInstall], timeout: 0.15)
        phase.waiting = false
        resume?.resume()
        try await first.value
        let result = try await install.value
        XCTAssertEqual(result.action, "installed")
        let rules = await store.loadRules()
        XCTAssertEqual(rules.first(where: { $0.input == "f13" })?.action.outputString, "f14",
                       "Pack install must preserve the source committed while it waited")
    }

    func testCallbackCannotReenterAnyPackCommand() async throws {
        let directory = try XCTUnwrap(tempDir)
        let facade = try XCTUnwrap(facade)
        let gate = ConfigurationOperationGate(configurationDirectory: directory)
        let operations: [@MainActor @Sendable () async throws -> CLIPackInstallResult] = [
            { try await facade.installPack(nameOrId: "chord-groups", dryRun: true) },
            { try await facade.uninstallPack(nameOrId: "chord-groups", dryRun: true) },
            { try await facade.configurePack(nameOrId: "home-row-mods", settingValues: ["holdTimeout": 200], dryRun: true) }
        ]
        try await gate.withOperation { @MainActor _ in
            for operation in operations {
                do {
                    _ = try await operation()
                    XCTFail("Pack commands must reject callback reentry before reading or staging state")
                } catch ConfigurationOperationGate.Failure.recursiveOperation {
                    // Expected before early exits as well as actual mutations.
                }
            }
        }
    }

    private final class AdmissionPhase {
        var waiting = true
    }

    private func ensureUninstalled(_ packID: String) async throws {
        if await installedPacks.isInstalled(packID: packID) {
            try await installedPacks.remove(packID: packID)
        }
    }

    // MARK: - listPacks

    func testListPacksReturnsAllStarterKitPacks() async {
        let packs = await facade.listPacks()
        XCTAssertEqual(packs.count, PackRegistry.starterKit.count)
    }

    func testListPacksShowsInstalledStatus() async throws {
        let record = InstalledPackRecord(packID: testPackID, version: "1.0.0")
        try await installedPacks.upsert(record)

        let packs = await facade.listPacks()
        let found = packs.first(where: { $0.id == testPackID })
        XCTAssertNotNil(found)
        XCTAssertTrue(found?.isInstalled == true)
    }

    // MARK: - showPack

    func testShowPackByExactName() async throws {
        let detail = try await facade.showPack(nameOrId: "Vim Navigation")
        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.id, "com.keypath.pack.vim-navigation")
    }

    func testShowPackBySlug() async throws {
        let detail = try await facade.showPack(nameOrId: "vim-navigation")
        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.id, "com.keypath.pack.vim-navigation")
    }

    func testShowPackByFullID() async throws {
        let detail = try await facade.showPack(nameOrId: "com.keypath.pack.vim-navigation")
        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.name, "Vim Navigation")
    }

    func testShowPackNotFoundReturnsNil() async throws {
        let detail = try await facade.showPack(nameOrId: "nonexistent-pack-zzz")
        XCTAssertNil(detail)
    }

    func testShowPackBySubstringUnique() async throws {
        let detail = try await facade.showPack(nameOrId: "Chord")
        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.id, "com.keypath.pack.chord-groups")
    }

    func testShowPackIncludesQuickSettings() async throws {
        let detail = try await facade.showPack(nameOrId: "home-row-mods")
        XCTAssertNotNil(detail)
        XCTAssertFalse(detail!.quickSettings.isEmpty)
        XCTAssertEqual(detail!.quickSettings.first?.id, "holdTimeout")
    }

    func testShowPackIncludesDependencies() async throws {
        let detail = try await facade.showPack(nameOrId: "delete-enhancement")
        XCTAssertNotNil(detail)
        XCTAssertFalse(detail!.dependencies.isEmpty)
    }

    // MARK: - Name Resolution Edge Cases

    func testResolvePackAmbiguousThrows() async throws {
        // "Navigation" matches both "Vim Navigation" and "Fast Navigation"
        do {
            _ = try await facade.showPack(nameOrId: "Navigation")
            XCTFail("Should throw AmbiguousPackMatch")
        } catch is AmbiguousPackMatch {
            // expected
        }
    }

    func testResolvePackCaseInsensitive() async throws {
        let detail = try await facade.showPack(nameOrId: "VIM NAVIGATION")
        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.id, "com.keypath.pack.vim-navigation")
    }

    // MARK: - installPack / uninstallPack

    func testQuickLauncherAsksInTheTerminalBeforeChangingCustomCaps() async throws {
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        var caps = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.capsLockRemap })
        caps.isEnabled = true
        caps.configuration = .tapHoldPicker(TapHoldPickerConfig(
            inputKey: "caps", tapOptions: caps.configuration.tapHoldPickerConfig?.tapOptions ?? [],
            holdOptions: caps.configuration.tapHoldPickerConfig?.holdOptions ?? [],
            selectedTapOutput: "bspc", selectedHoldOutput: "hyper"
        ))
        try await store.saveCollections([caps])
        let launcher = PackRegistry.launcher.id
        for preview in [true, false] {
            do {
                _ = try await facade.installPack(nameOrId: launcher, dryRun: preview)
                XCTFail("The command must surface the settings decision")
            } catch let issue as CLIPackNeedsChoice {
                XCTAssertEqual(issue.fix, .keepSettings)
            }
            let record = await installedPacks.record(for: launcher)
            XCTAssertNil(record)
        }
        let installed = try await facade.installPack(nameOrId: launcher, resolving: .keepSettings)
        XCTAssertEqual(installed.action, "installed")
        let current = try await store.loadForMutation()
        XCTAssertEqual(current.first { $0.id == caps.id }?.configuration, caps.configuration)
        for preview in [true, false] {
            do {
                _ = try await facade.uninstallPack(nameOrId: launcher, dryRun: preview)
                XCTFail("Uninstall must also surface the choice")
            } catch let issue as CLIPackNeedsChoice {
                XCTAssertEqual(issue.fix, .keepSettings)
            }
        }
        let preview = try await facade.uninstallPack(nameOrId: launcher, keepSettings: true, dryRun: true)
        XCTAssertEqual(preview.action, "would-uninstall")
        let remaining = await installedPacks.record(for: launcher)
        XCTAssertNotNil(remaining)
        _ = try await facade.uninstallPack(nameOrId: launcher, keepSettings: true)
        let final = try await store.loadForMutation()
        XCTAssertEqual(final.first { $0.id == caps.id }?.configuration, caps.configuration)
    }

    func testInstallAndUninstallRoundTrip() async throws {
        try await ensureUninstalled(testPackID)

        let installResult = try await facade.installPack(nameOrId: testPackSlug)
        XCTAssertEqual(installResult.action, "installed")
        XCTAssertEqual(installResult.packName, testPackName)

        let isInstalled = await installedPacks.isInstalled(packID: testPackID)
        XCTAssertTrue(isInstalled)

        let uninstallResult = try await facade.uninstallPack(nameOrId: testPackSlug)
        XCTAssertEqual(uninstallResult.action, "uninstalled")

        let stillInstalled = await installedPacks.isInstalled(packID: testPackID)
        XCTAssertFalse(stillInstalled)
    }

    /// Every clash must go in one save, which only the app can ask about.
    func testTurningOffOneOfSeveralClashesSaysWhereToSettleTheRest() async throws {
        let store = RuleCollectionStore(fileURL: tempDir.appendingPathComponent("RuleCollections.json"))
        let pairs = ["f17", "f18"].flatMap { key in
            ["a", "b"].map {
                RuleCollection(name: "\(key) \($0)", summary: "", category: .custom, mappings: [KeyMapping(input: key, action: .keystroke(key: $0))])
            }
        }
        try await store.saveCollections(RuleCollectionCatalog().defaultCollections() + pairs)
        do {
            _ = try await facade.setCollection(nameOrId: "f17 a", enabled: false)
            XCTFail("The other clash stops the save")
        } catch {
            XCTAssertTrue("\(error.localizedDescription)".contains("Open KeyPath and change any rule"), "\(error)")
        }
        do {
            _ = try await facade.deleteCollection(nameOrId: "f17 a")
            XCTFail("The other clash stops the save")
        } catch {
            XCTAssertTrue("\(error.localizedDescription)".contains("Open KeyPath and change any rule"), "\(error)")
        }
        let saved = try await store.loadForMutation()
        XCTAssertEqual(saved.filter { item in pairs.contains { $0.id == item.id } }.map(\.isEnabled), [true, true, true, true])
    }

    /// A rule that takes a pack's key turns the pack off for good: the CLI says so and
    /// can turn it on again, Undo brings it back as it was, and a relaunch does not.
    func testAPackTurnedOffByAClashingRuleIsOffEverywhere() async throws {
        let pack = PackRegistry.capsLockToEscape
        _ = try await facade.installPack(nameOrId: pack.id)
        let original = await installedPacks.record(for: pack.id)
        func isListedOn() async -> Bool? {
            await facade.listPacks().first { $0.id == pack.id }?.isInstalled
        }
        func launch() async throws -> RuleCollectionsManager {
            let directory = try XCTUnwrap(tempDir)
            let manager = RuleCollectionsManager(
                ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")),
                configurationService: ConfigurationService(configDirectory: directory.path),
                installedPackTracker: installedPacks
            )
            manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
            await manager.bootstrap()
            return manager
        }

        let manager = try await launch()
        let rule = CustomRule(input: "caps", action: .keystroke(key: "tab"))
        let saved = await manager.saveRemap(rule)
        XCTAssertTrue(saved.saved)
        var isOn = await isListedOn()
        XCTAssertEqual(isOn, false)

        let undone = try await manager.undoRemap(XCTUnwrap(saved.undo))
        XCTAssertTrue(undone)
        let restored = await installedPacks.record(for: pack.id)
        XCTAssertEqual(restored, original)

        // Launcher uses Caps Lock Remap too, but did not switch it off.
        let launcher = try XCTUnwrap(PackRegistry.starterKit.first { other in
            other.id != pack.id && other.managedDefaults.contains { $0.collectionID == pack.associatedCollectionID }
        })
        try await installedPacks.upsert(InstalledPackRecord(packID: launcher.id, version: launcher.version))
        _ = await manager.saveRemap(rule)
        isOn = await isListedOn()
        XCTAssertEqual(isOn, false)
        try await installedPacks.remove(packID: launcher.id)

        // A record an earlier version left behind is cleared, and Undo does not revive it.
        try await installedPacks.upsert(XCTUnwrap(original))
        let unrelated = await manager.saveRemap(CustomRule(input: "f13", action: .keystroke(key: "f14")))
        let unrelatedUndone = try await manager.undoRemap(XCTUnwrap(unrelated.undo))
        XCTAssertTrue(unrelatedUndone)
        isOn = await isListedOn()
        XCTAssertEqual(isOn, false)

        _ = await manager.removeCustomRule(id: rule.id)
        let relaunched = try await launch()
        XCTAssertEqual(relaunched.ruleCollections.first { $0.id == pack.associatedCollectionID }?.isEnabled, false)

        let installed = try await facade.installPack(nameOrId: pack.id)
        XCTAssertEqual(installed.action, "installed")
        isOn = await isListedOn()
        XCTAssertEqual(isOn, true)
    }

    func testInstallAlreadyInstalledReturnsAlreadyInstalled() async throws {
        let record = InstalledPackRecord(packID: testPackID, version: "1.0.0")
        try await installedPacks.upsert(record)

        let result = try await facade.installPack(nameOrId: testPackSlug)
        XCTAssertEqual(result.action, "already-installed")
    }

    func testUninstallNotInstalledReturnsNotInstalled() async throws {
        try await ensureUninstalled(testPackID)

        let result = try await facade.uninstallPack(nameOrId: testPackSlug)
        XCTAssertEqual(result.action, "not-installed")
    }

    func testInstallDryRun() async throws {
        try await ensureUninstalled(testPackID)

        let result = try await facade.installPack(nameOrId: testPackSlug, dryRun: true)
        XCTAssertEqual(result.action, "would-install")

        let isInstalled = await installedPacks.isInstalled(packID: testPackID)
        XCTAssertFalse(isInstalled)
    }

    func testUninstallDryRun() async throws {
        let record = InstalledPackRecord(packID: testPackID, version: "1.0.0")
        try await installedPacks.upsert(record)

        let result = try await facade.uninstallPack(nameOrId: testPackSlug, dryRun: true)
        XCTAssertEqual(result.action, "would-uninstall")

        let stillInstalled = await installedPacks.isInstalled(packID: testPackID)
        XCTAssertTrue(stillInstalled)
    }

    func testInstallNotFoundThrows() async throws {
        do {
            _ = try await facade.installPack(nameOrId: "nonexistent-zzz")
            XCTFail("Should throw CLIPackNotFound")
        } catch is CLIPackNotFound {
            // expected
        }
    }

    func testInstallWithInvalidSettingKeyThrows() async throws {
        // Use a pack that's not installed and has no quick settings
        try await ensureUninstalled(testPackID)

        do {
            _ = try await facade.installPack(
                nameOrId: testPackSlug,
                settingValues: ["bogusKey": 999]
            )
            XCTFail("Should throw CLIPackSettingError")
        } catch is CLIPackSettingError {
            // expected
        }
    }

    func testInstallWithValidQuickSettings() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")

        let result = try await facade.installPack(
            nameOrId: "home-row-mods",
            settingValues: ["holdTimeout": 200]
        )
        XCTAssertEqual(result.action, "installed")
        XCTAssertEqual(result.quickSettingValues["holdTimeout"], 200)
    }

    func testInstallRequiresReviewBeforeDisablingAConflictingRule() async throws {
        let ruleStore = try CustomRulesStore(fileURL: XCTUnwrap(tempDir).appendingPathComponent("CustomRules.json"))
        let existingRule = CustomRule(title: "My Caps Lock rule", input: "caps", action: .keystroke(key: "tab"))
        try await ruleStore.saveRules([existingRule])

        do {
            _ = try await facade.installPack(nameOrId: "caps-lock-to-escape")
            XCTFail("CLI pack installation must not silently disable an existing custom rule")
        } catch let error as CLIPackNeedsChoice {
            XCTAssertEqual(error.fix, .replaceClashes)
            XCTAssertTrue(error.details.joined().contains(existingRule.displayTitle), "\(error)")
        }

        let persistedRules = await ruleStore.loadRules()
        XCTAssertEqual(persistedRules.first?.id, existingRule.id)
        XCTAssertTrue(persistedRules.first?.isEnabled == true)
        let isInstalled = await installedPacks.isInstalled(packID: "com.keypath.pack.caps-lock-to-escape")
        XCTAssertFalse(isInstalled)
    }

    func testInstallRejectsOutOfRangeQuickSetting() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")

        do {
            _ = try await facade.installPack(
                nameOrId: "home-row-mods",
                settingValues: ["holdTimeout": 999],
                dryRun: true
            )
            XCTFail("Should throw CLIPackSettingValueError")
        } catch let error as CLIPackSettingValueError {
            XCTAssertEqual(error.settingKey, "holdTimeout")
            XCTAssertTrue(error.description.contains("between 120 ms and 300 ms"))
        }
    }

    // MARK: - configurePack

    func testConfigurePackUpdatesSettings() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")
        _ = try await facade.installPack(nameOrId: "home-row-mods", settingValues: ["holdTimeout": 200])

        let result = try await facade.configurePack(
            nameOrId: "home-row-mods",
            settingValues: ["holdTimeout": 250]
        )
        XCTAssertEqual(result.action, "configured")
        XCTAssertEqual(result.quickSettingValues["holdTimeout"], 250)
    }

    func testConfigurePackDryRun() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")
        _ = try await facade.installPack(nameOrId: "home-row-mods", settingValues: ["holdTimeout": 200])

        let result = try await facade.configurePack(
            nameOrId: "home-row-mods",
            settingValues: ["holdTimeout": 300],
            dryRun: true
        )
        XCTAssertEqual(result.action, "would-configure")
        XCTAssertEqual(result.quickSettingValues["holdTimeout"], 300)

        // Verify actual value unchanged
        let current = await installedPacks.record(for: "com.keypath.pack.home-row-mods")
        XCTAssertEqual(current?.quickSettingValues["holdTimeout"], 200)
    }

    func testConfigurePackRejectsOutOfRangeQuickSetting() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")
        _ = try await facade.installPack(nameOrId: "home-row-mods", settingValues: ["holdTimeout": 200])

        do {
            _ = try await facade.configurePack(
                nameOrId: "home-row-mods",
                settingValues: ["holdTimeout": 999],
                dryRun: true
            )
            XCTFail("Should throw CLIPackSettingValueError")
        } catch let error as CLIPackSettingValueError {
            XCTAssertEqual(error.settingKey, "holdTimeout")
            XCTAssertTrue(error.description.contains("between 120 ms and 300 ms"))
        }
    }

    func testConfigurePackNotInstalledReturnsNotInstalled() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")

        let result = try await facade.configurePack(
            nameOrId: "home-row-mods",
            settingValues: ["holdTimeout": 250]
        )
        XCTAssertEqual(result.action, "not-installed")
    }

    func testConfigurePackInvalidSettingThrows() async throws {
        try await ensureUninstalled("com.keypath.pack.home-row-mods")
        _ = try await facade.installPack(nameOrId: "home-row-mods", settingValues: ["holdTimeout": 200])

        do {
            _ = try await facade.configurePack(
                nameOrId: "home-row-mods",
                settingValues: ["bogus": 123]
            )
            XCTFail("Should throw CLIPackSettingError")
        } catch is CLIPackSettingError {
            // expected
        }
    }
}
