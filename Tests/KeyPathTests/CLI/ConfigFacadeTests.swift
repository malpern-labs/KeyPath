import Darwin
@testable import KeyPathAppKit
@testable import KeyPathCLISupport
import KeyPathCore
import KeyPathRulesCore
import XCTest

final class ConfigFacadeTests: XCTestCase {
    private var tempRoot: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigFacadeTests-\(UUID().uuidString)", isDirectory: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: tempRoot.lastPathComponent))
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            defaults?.removePersistentDomain(forName: tempRoot.lastPathComponent)
            try? FileManager.default.removeItem(at: tempRoot)
        }
        defaults = nil
        tempRoot = nil
    }

    func testBackupConfigSnapshotsResolvedSymlinkDirectory() async throws {
        let liveTarget = tempRoot.appendingPathComponent("dotfiles-keypath", isDirectory: true)
        let configLink = tempRoot.appendingPathComponent(".config/keypath", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)

        try createSymlinkedConfig(link: configLink, target: liveTarget)
        try "original".write(to: liveTarget.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)

        let archive = ConfigurationArchive(configDirectory: configLink.path, preferenceDefaults: defaults)
        let result = try await archive.backupConfig(outputPath: backup.path)

        XCTAssertEqual(result.sourcePath, configLink.path)
        XCTAssertEqual(result.backupPath, backup.path)
        XCTAssertEqual(result.copiedItems, ["RuleCollections.json"])
        XCTAssertFalse(isSymbolicLink(backup), "Backup must be an immutable directory snapshot, not a symlink.")

        try "mutated".write(to: liveTarget.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)
        let restored = try String(contentsOf: backup.appendingPathComponent("RuleCollections.json"), encoding: .utf8)
        XCTAssertEqual(restored, "original")
    }

    func testRestoreConfigPreservesDestinationSymlinkAndRestoresSnapshotContents() async throws {
        let liveTarget = tempRoot.appendingPathComponent("dotfiles-keypath", isDirectory: true)
        let configLink = tempRoot.appendingPathComponent(".config/keypath", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)

        try createSymlinkedConfig(link: configLink, target: liveTarget)
        try "original".write(to: liveTarget.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)

        let archive = ConfigurationArchive(configDirectory: configLink.path, preferenceDefaults: defaults)
        _ = try await archive.backupConfig(outputPath: backup.path)

        try "mutated".write(to: liveTarget.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)
        _ = try await archive.restoreConfig(from: backup.path, reload: false)

        let restored = try String(contentsOf: liveTarget.appendingPathComponent("RuleCollections.json"), encoding: .utf8)
        XCTAssertEqual(restored, "original")
        XCTAssertTrue(isSymbolicLink(configLink), "Restore should preserve the configured ~/.config/keypath symlink.")
    }

    // MARK: - #881 regression: restore must never gut the config dir

    func testRestoreConfigPrunesExtraneousItemsButKeepsBackupContents() async throws {
        let configDir = tempRoot.appendingPathComponent("config", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        try "rules".write(to: configDir.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)
        try "kbd".write(to: configDir.appendingPathComponent("keypath.kbd"), atomically: true, encoding: .utf8)

        let archive = ConfigurationArchive(configDirectory: configDir.path, preferenceDefaults: defaults)
        _ = try await archive.backupConfig(outputPath: backup.path)

        // Post-backup drift: one mutation, one new file that isn't in the backup.
        try "mutated".write(to: configDir.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)
        try "extra".write(to: configDir.appendingPathComponent("DeviceSelection.json"), atomically: true, encoding: .utf8)

        _ = try await archive.restoreConfig(from: backup.path, reload: false)

        let items = try FileManager.default.contentsOfDirectory(atPath: configDir.path).sorted()
        XCTAssertEqual(items, ["RuleCollections.json", "keypath.kbd"], "Extraneous post-backup files should be pruned")
        XCTAssertEqual(
            try String(contentsOf: configDir.appendingPathComponent("RuleCollections.json"), encoding: .utf8),
            "rules",
            "Mutated file should be restored to its backup contents"
        )
    }

    /// Restoring an old record of which process holds each keyboard stopped remapping for good.
    /// Restoring rules without the Leader setting left Space acting as a Leader shown as off.
    @MainActor
    func testRestoreReturnsRulesAndSettingsTogetherAndLeavesLiveStateAlone() async throws {
        let hudKey = RecoverableRuleWrite.PreferenceRole.contextHUDTriggerMode.key
        let on = LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        let off = LeaderKeyPreference.default
        for (name, saved, now) in [("off", off, on), ("on", on, off)] {
            let root = tempRoot.appendingPathComponent(name, isDirectory: true)
            let config = root.appendingPathComponent("config", isDirectory: true)
            let journals = SessionCapsRuntimeSupport.journalDirectory(configPath: config.appendingPathComponent("keypath.kbd").path)
            let live = [journals.appendingPathComponent("record.json"), config.appendingPathComponent(".keypath-rule-write.lock")]
            try FileManager.default.createDirectory(at: journals, withIntermediateDirectories: true)
            let rules = config.appendingPathComponent("RuleCollections.json")

            func write(_ leader: LeaderKeyPreference, trigger: ContextHUDTriggerMode) async throws -> Data {
                for file in live {
                    try Data(trigger.rawValue.utf8).write(to: file)
                }
                let collections = leaderKeyCollections(selectedOutput: "tab").map { collection in
                    var collection = collection
                    if collection.id == RuleCollectionIdentifier.leaderKey { collection.isEnabled = leader.enabled }
                    return collection
                }
                try await RuleCollectionStore(fileURL: rules).saveCollections(collections)
                try storeLeaderPreference(leader)
                defaults.set(trigger.rawValue, forKey: hudKey)
                return try Data(contentsOf: rules)
            }

            let savedRules = try await write(saved, trigger: .holdToShow)
            let archive = ConfigurationArchive(configDirectory: config.path, preferenceDefaults: defaults)
            let backup = root.appendingPathComponent("backup", isDirectory: true)
            let copied = try await archive.backupConfig(outputPath: backup.path).copiedItems
            XCTAssertEqual(copied, ["RuleCollections.json"])

            // A backup made by an earlier version has the live state in it, and no settings.
            let earlier = root.appendingPathComponent("earlier", isDirectory: true)
            try FileManager.default.copyItem(at: config, to: earlier)
            let unsaved = ConfigurationArchive(
                configDirectory: config.path, preferenceDefaults: defaults, synchronizePreferences: { _ in false }
            )
            for source in [backup, earlier] {
                let label = "Leader \(name), \(source.lastPathComponent)"
                let currentRules = try await write(now, trigger: .tapToToggle)
                let entries = try FileManager.default.contentsOfDirectory(atPath: config.path).sorted()

                do {
                    _ = try await unsaved.restoreConfig(from: source.path, reload: false)
                    XCTFail("\(label): settings that cannot be saved must fail the restore")
                } catch {}
                XCTAssertEqual(try Data(contentsOf: rules), currentRules, label)
                XCTAssertEqual(try storedLeaderPreference(), now, label)
                XCTAssertEqual(defaults.string(forKey: hudKey), ContextHUDTriggerMode.tapToToggle.rawValue, label)

                _ = try await archive.restoreConfig(from: source.path, reload: false)
                XCTAssertEqual(try Data(contentsOf: rules), savedRules, label)
                XCTAssertEqual(try storedLeaderPreference().enabled, saved.enabled, label)
                if saved.enabled { XCTAssertEqual(try storedLeaderPreference().key, saved.key, label) }
                let trigger: ContextHUDTriggerMode = source == backup ? .holdToShow : .tapToToggle
                XCTAssertEqual(defaults.string(forKey: hudKey), trigger.rawValue, label)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: config.path).sorted(), entries, label)
                for file in live {
                    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), ContextHUDTriggerMode.tapToToggle.rawValue, label)
                }
            }
        }
    }

    func testRestoreCopyFailureKeepsLiveFilesAndSkipsPrune() async throws {
        let configDir = tempRoot.appendingPathComponent("config", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: configDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: backup, withIntermediateDirectories: true)

        let configFile = configDir.appendingPathComponent("keypath.kbd")
        let rulesFile = configDir.appendingPathComponent("CustomRules.json")
        let extraFile = configDir.appendingPathComponent("device-selection.json")
        try "live config".write(to: configFile, atomically: true, encoding: .utf8)
        try "live rules".write(to: rulesFile, atomically: true, encoding: .utf8)
        try "selection".write(to: extraFile, atomically: true, encoding: .utf8)
        try "backup config".write(to: backup.appendingPathComponent(configFile.lastPathComponent), atomically: true, encoding: .utf8)
        let unreadable = backup.appendingPathComponent(rulesFile.lastPathComponent)
        try "backup rules".write(to: unreadable, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        try XCTSkipIf(fileManager.isReadableFile(atPath: unreadable.path), "Requires an unprivileged test runner")

        let archive = ConfigurationArchive(configDirectory: configDir.path, preferenceDefaults: defaults)
        do {
            _ = try await archive.restoreConfig(from: backup.path, reload: false)
            XCTFail("Expected restore to reject the unreadable backup item")
        } catch {
            XCTAssertEqual(try String(contentsOf: configFile, encoding: .utf8), "live config")
            XCTAssertEqual(try String(contentsOf: rulesFile, encoding: .utf8), "live rules")
            XCTAssertEqual(try String(contentsOf: extraFile, encoding: .utf8), "selection")
            XCTAssertEqual(
                try Set(fileManager.contentsOfDirectory(atPath: configDir.path)),
                Set([configFile.lastPathComponent, rulesFile.lastPathComponent, extraFile.lastPathComponent])
            )
        }
    }

    func testRestoreRollsBackWhenLiveFileCannotBeReplaced() async throws {
        let configDir = tempRoot.appendingPathComponent("config", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: configDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: backup, withIntermediateDirectories: true)

        let newFile = configDir.appendingPathComponent("a-new.kbd")
        let configFile = configDir.appendingPathComponent("keypath.kbd")
        let locked = configDir.appendingPathComponent("z-locked.kbd")
        try "live config".write(to: configFile, atomically: true, encoding: .utf8)
        try "live locked config".write(to: locked, atomically: true, encoding: .utf8)
        try "backup new".write(to: backup.appendingPathComponent(newFile.lastPathComponent), atomically: true, encoding: .utf8)
        try "backup config".write(to: backup.appendingPathComponent(configFile.lastPathComponent), atomically: true, encoding: .utf8)
        try "backup locked".write(to: backup.appendingPathComponent(locked.lastPathComponent), atomically: true, encoding: .utf8)
        try XCTSkipUnless(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0, "Requires support for user-immutable files")
        defer { _ = chflags(locked.path, 0) }

        let archive = ConfigurationArchive(configDirectory: configDir.path, preferenceDefaults: defaults)
        do {
            _ = try await archive.restoreConfig(from: backup.path, reload: false)
            XCTFail("Expected the immutable entry to prevent restore")
        } catch {
            XCTAssertFalse(fileManager.fileExists(atPath: newFile.path))
            XCTAssertEqual(try String(contentsOf: configFile, encoding: .utf8), "live config")
            XCTAssertEqual(try String(contentsOf: locked, encoding: .utf8), "live locked config")
            XCTAssertEqual(
                try Set(fileManager.contentsOfDirectory(atPath: configDir.path)),
                Set([configFile.lastPathComponent, locked.lastPathComponent])
            )
        }
    }

    func testRestoreConfigSucceedsDespiteTransientValidationArtifact() async throws {
        let configDir = tempRoot.appendingPathComponent("config", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        try "rules".write(to: configDir.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)

        let archive = ConfigurationArchive(configDirectory: configDir.path, preferenceDefaults: defaults)
        _ = try await archive.backupConfig(outputPath: backup.path)

        // The #881 trigger: a transient validation temp file appears in the
        // config dir before restore. The restore must neither fail on it nor
        // treat it as data to prune-race against.
        try "tmp".write(
            to: configDir.appendingPathComponent("temp_validation_5C63A449.kbd.sb-d92874d0-FutVpa"),
            atomically: true, encoding: .utf8
        )

        _ = try await archive.restoreConfig(from: backup.path, reload: false)

        XCTAssertEqual(
            try String(contentsOf: configDir.appendingPathComponent("RuleCollections.json"), encoding: .utf8),
            "rules"
        )
    }

    func testBackupConfigSkipsTransientValidationArtifacts() async throws {
        let configDir = tempRoot.appendingPathComponent("config", isDirectory: true)
        let backup = tempRoot.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        try "rules".write(to: configDir.appendingPathComponent("RuleCollections.json"), atomically: true, encoding: .utf8)
        try "tmp".write(to: configDir.appendingPathComponent("temp_validation_AB12.kbd"), atomically: true, encoding: .utf8)

        try "pending".write(
            to: configDir.appendingPathComponent(".keypath-session-validation-pending.kbd"),
            atomically: true, encoding: .utf8
        )

        let archive = ConfigurationArchive(configDirectory: configDir.path, preferenceDefaults: defaults)
        let result = try await archive.backupConfig(outputPath: backup.path)

        XCTAssertEqual(result.copiedItems, ["RuleCollections.json"], "Backups should not capture transient validation temp files")
    }

    func testRestoreConfigRejectsBackupPathThatResolvesToActiveConfigDirectory() async throws {
        let liveTarget = tempRoot.appendingPathComponent("dotfiles-keypath", isDirectory: true)
        let configLink = tempRoot.appendingPathComponent(".config/keypath", isDirectory: true)

        try createSymlinkedConfig(link: configLink, target: liveTarget)

        let archive = ConfigurationArchive(configDirectory: configLink.path, preferenceDefaults: defaults)
        do {
            _ = try await archive.restoreConfig(from: liveTarget.path, reload: false)
            XCTFail("Expected restore to reject backup paths that resolve to the active config directory.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("active config directory"))
        }
    }

    func testApplyConfigurationDryRunDoesNotWriteActiveConfigOrReload() async throws {
        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let configFile = configDirectory.appendingPathComponent("keypath.kbd")
        try "original config".write(to: configFile, atomically: true, encoding: .utf8)

        let reloadProbe = ReloadProbe()
        let facade = ConfigFacade(
            configDirectory: configDirectory.path,
            ruleCollectionLoader: { [] },
            customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { await reloadProbe.reload() }
        )

        let result = try await facade.applyConfiguration(dryRun: true)
        let reloadCount = await reloadProbe.count

        XCTAssertEqual(result.dryRun, true)
        XCTAssertFalse(result.reloadSuccess)
        XCTAssertEqual(reloadCount, 0)
        XCTAssertEqual(try String(contentsOf: configFile, encoding: .utf8), "original config")

        XCTAssertFalse(FileManager.default.fileExists(
            atPath: RecoverableRuleWrite.journalURL(configDirectory, scope: .rawConfig).path
        ))
    }

    @MainActor
    func testDryRunPreservesInterruptedRawConfiguration() async throws {
        try await assertDryRunPreservesInterruptedWrite(includePreference: false)
    }

    @MainActor
    func testDryRunPreservesInterruptedLeaderPreference() async throws {
        try await assertDryRunPreservesInterruptedWrite(includePreference: true)
    }

    @MainActor
    private func assertDryRunPreservesInterruptedWrite(includePreference: Bool) async throws {
        let directory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = directory.appendingPathComponent("keypath.kbd")
        let before = Data("before-config".utf8)
        let interrupted = Data("interrupted-config".utf8)
        try DurableRuleFile.write(before, config)
        let key = PreferencesService.leaderKeyPreferenceKey
        let priorPreference = try JSONEncoder().encode(LeaderKeyPreference.default)
        let attemptedPreference = try JSONEncoder().encode(
            LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        )
        defaults.set(priorPreference, forKey: key)
        _ = try RecoverableRuleWrite.stage(
            files: ["config": config], contents: ["config": interrupted],
            directory: directory, scope: .rawConfig,
            preferences: includePreference ? defaults : nil,
            preferenceChanges: includePreference
                ? [.leader(before: priorPreference, after: attemptedPreference)] : []
        )
        let journal = RecoverableRuleWrite.journalURL(directory, scope: .rawConfig)
        let journalBefore = try Data(contentsOf: journal)
        let preferenceBefore = defaults.data(forKey: key)
        let probe = ReloadProbe()
        let facade = ConfigFacade(
            configDirectory: directory.path,
            ruleCollectionLoader: { [] }, customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { await probe.reload() }
        )

        do {
            _ = try await facade.applyConfiguration(dryRun: true)
            XCTFail("Preview must refuse while recovery is pending")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("recovery"))
        }
        XCTAssertEqual(try Data(contentsOf: config), interrupted)
        XCTAssertEqual(try? Data(contentsOf: journal), journalBefore)
        XCTAssertEqual(defaults.data(forKey: key), preferenceBefore)
        let reloadCount = await probe.count
        XCTAssertEqual(reloadCount, 0)
    }

    /// The first apply saves the Leader preference but not the collections file,
    /// so the second must still move the activators off the freed key.
    @MainActor
    func testApplyingTwiceKeepsARuleOnTheKeyTheLeaderLeft() async throws {
        var leader = try XCTUnwrap(
            leaderKeyCollections(selectedOutput: "tab").first { $0.id == RuleCollectionIdentifier.leaderKey }
        )
        leader.momentaryActivator = MomentaryActivator(input: "space", targetLayer: .navigation)
        let collections = [leader]
        let facade = ConfigFacade(
            configDirectory: tempRoot.appendingPathComponent("config", isDirectory: true).path,
            ruleCollectionLoader: { collections },
            customRuleLoader: { [CustomRule(input: "space", action: .keystroke(key: "esc"))] },
            preferenceDefaults: defaults, reloadHandler: { true }
        )
        _ = try await facade.applyConfiguration()
        _ = try await facade.applyConfiguration()
    }

    // MARK: - #889: CLI apply must honor the Leader Key collection's selectedOutput

    /// Builds the default catalog with the Leader Key collection enabled and its
    /// `selectedOutput` set to `key` — mirrors a headless `keypath-cli collection` / JSON edit.
    private func leaderKeyCollections(selectedOutput key: String) -> [RuleCollection] {
        RuleCollectionCatalog().defaultCollections().map { collection -> RuleCollection in
            var collection = collection
            if collection.id == RuleCollectionIdentifier.leaderKey {
                collection.isEnabled = true
                collection.configuration.updateSelectedOutput(key)
            }
            return collection
        }
    }

    /// Issue #889: the standalone `keypath-cli config apply` path generates config via ConfigFacade →
    /// ConfigurationService, which derives the primary leader binding from
    /// `leaderKeyPreference`. A headless mutation of the Leader Key collection's
    /// `selectedOutput` never touched that preference, so the generated config silently kept
    /// the old leader key. Applying must now reconcile the preference from the collection.
    @MainActor
    func testApplyConfigurationReconcilesLeaderKeyFromSelectedOutput() async throws {
        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)

        // Preference starts at the default ("space"); the loaded collection asks for "tab".
        try storeLeaderPreference(.default)

        let collections = leaderKeyCollections(selectedOutput: "tab")
        let facade = ConfigFacade(
            configDirectory: configDirectory.path,
            ruleCollectionLoader: { collections },
            customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { true }
        )

        _ = try await facade.applyConfiguration(dryRun: false)

        XCTAssertEqual(
            try storedLeaderPreference().key, "tab",
            "CLI apply should reconcile leaderKeyPreference from the collection's selectedOutput (#889)"
        )
        XCTAssertTrue(try storedLeaderPreference().enabled)

        // The generated config on disk must reflect the reconciled leader key in the
        // Primary Leader Key block, not the stale default. The leader block is annotated with
        // a unique "Primary Leader Key (System Preference)" header followed by ";; Input: <key>".
        let configFile = configDirectory.appendingPathComponent("keypath.kbd")
        let generated = try String(contentsOf: configFile, encoding: .utf8)
        XCTAssertTrue(
            generated.contains("Primary Leader Key (System Preference)"),
            "An enabled leader key should emit a Primary Leader Key block"
        )
        XCTAssertTrue(
            generated.contains(";; Input: tab"),
            "Leader block should bind the reconciled leader key 'tab'"
        )
        XCTAssertFalse(
            generated.contains(";; Input: space"),
            "Leader block must not retain the stale default leader key 'space'"
        )
    }

    /// Issue #889: a dry run previews the reconciled config but must not persist the
    /// reconciled `leaderKeyPreference`.
    @MainActor
    func testApplyConfigurationDryRunDoesNotPersistReconciledLeaderKey() async throws {
        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)

        try storeLeaderPreference(.default)

        let collections = leaderKeyCollections(selectedOutput: "tab")
        let facade = ConfigFacade(
            configDirectory: configDirectory.path,
            ruleCollectionLoader: { collections },
            customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { true }
        )

        let result = try await facade.applyConfiguration(dryRun: true)

        XCTAssertEqual(result.dryRun, true)
        XCTAssertEqual(
            try storedLeaderPreference().key, "space",
            "A dry run must not persist the reconciled leader-key preference"
        )
        // And it must not write the active config.
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: configDirectory.appendingPathComponent("keypath.kbd").path),
            "Dry run must not write the active config file"
        )
    }

    @MainActor
    func testFailedApplyDoesNotPersistReconciledLeaderKey() async throws {
        let blockedDirectory = tempRoot.appendingPathComponent("blocked")
        try Data("not-a-directory".utf8).write(to: blockedDirectory)
        try storeLeaderPreference(.default)

        let collections = leaderKeyCollections(selectedOutput: "tab")
        let facade = ConfigFacade(
            configDirectory: blockedDirectory.path,
            ruleCollectionLoader: { collections },
            customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { true }
        )

        do {
            _ = try await facade.applyConfiguration(dryRun: false)
            XCTFail("Expected CLI apply to fail before committing its retained transaction")
        } catch {}

        XCTAssertEqual(try storedLeaderPreference(), .default)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(blockedDirectory, scope: .rawConfig).path)
        )
    }

    @MainActor
    func testApplyRecoversInterruptedRawLeaderTransactionBeforeReconciling() async throws {
        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let config = configDirectory.appendingPathComponent("keypath.kbd")
        try DurableRuleFile.write(Data("before-config".utf8), config)
        try storeLeaderPreference(.default)
        let beforeData = try XCTUnwrap(
            defaults.data(forKey: PreferencesService.leaderKeyPreferenceKey)
        )
        let attempted = LeaderKeyPreference(key: "tab", targetLayer: .navigation, enabled: true)
        _ = try RecoverableRuleWrite.stage(
            files: ["config": config], contents: ["config": Data("interrupted-config".utf8)],
            directory: configDirectory, scope: .rawConfig,
            preferences: defaults,
            preferenceChanges: [.leader(before: beforeData, after: JSONEncoder().encode(attempted))]
        )

        let collections = leaderKeyCollections(selectedOutput: "tab")
        let reloadProbe = ReloadProbe()
        let facade = ConfigFacade(
            configDirectory: configDirectory.path,
            ruleCollectionLoader: { collections }, customRuleLoader: { [] },
            preferenceDefaults: defaults,
            reloadHandler: { await reloadProbe.reload() }
        )
        _ = try await facade.applyConfiguration()

        let reloadCount = await reloadProbe.count
        XCTAssertEqual(reloadCount, 2)
        XCTAssertEqual(try storedLeaderPreference(), attempted)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: RecoverableRuleWrite.journalURL(configDirectory, scope: .rawConfig).path
        ))
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).contains(";; Input: tab"))
    }

    @MainActor
    func testApplyReconcilesMalformedStoredLeaderFromDefaultFallback() async throws {
        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defaults.set(
            Data("malformed".utf8), forKey: PreferencesService.leaderKeyPreferenceKey
        )

        let collections = leaderKeyCollections(selectedOutput: "tab")
        let facade = ConfigFacade(
            configDirectory: configDirectory.path,
            ruleCollectionLoader: { collections }, customRuleLoader: { [] },
            preferenceDefaults: defaults, reloadHandler: { true }
        )
        _ = try await facade.applyConfiguration()

        XCTAssertEqual(try storedLeaderPreference().key, "tab")
    }

    func testConcurrentAppliesUseTheirOwnGenerationPreferences() async throws {
        let otherSuite = tempRoot.lastPathComponent + "-other"
        let first = try XCTUnwrap(defaults)
        let second = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { second.removePersistentDomain(forName: otherSuite) }

        func fixture(key: String, defaults: UserDefaults, trigger: ContextHUDTriggerMode) throws -> (ConfigFacade, URL) {
            let directory = tempRoot.appendingPathComponent(key, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let preference = LeaderKeyPreference(key: key, targetLayer: .navigation, enabled: true)
            try defaults.set(JSONEncoder().encode(preference), forKey: PreferencesService.leaderKeyPreferenceKey)
            defaults.set(trigger.rawValue, forKey: RecoverableRuleWrite.PreferenceRole.contextHUDTriggerMode.key)
            let facade = ConfigFacade(
                configDirectory: directory.path, ruleCollectionLoader: { [] }, customRuleLoader: { [] },
                preferenceDefaults: defaults, reloadHandler: { true }
            )
            return (facade, directory.appendingPathComponent("keypath.kbd"))
        }

        let (tab, tabConfig) = try fixture(key: "tab", defaults: first, trigger: .tapToToggle)
        let (space, spaceConfig) = try fixture(key: "space", defaults: second, trigger: .holdToShow)
        async let tabResult = tab.applyConfiguration()
        async let spaceResult = space.applyConfiguration()
        _ = try await (tabResult, spaceResult)
        let tabContent = try String(contentsOf: tabConfig, encoding: .utf8)
        let spaceContent = try String(contentsOf: spaceConfig, encoding: .utf8)
        XCTAssertTrue(tabContent.contains(";; Input: tab"))
        XCTAssertTrue(tabContent.contains("(one-shot-press"))
        XCTAssertTrue(spaceContent.contains(";; Input: space"))
        XCTAssertFalse(spaceContent.contains("(one-shot-press"))
    }

    private func storeLeaderPreference(_ preference: LeaderKeyPreference) throws {
        try defaults.set(JSONEncoder().encode(preference), forKey: PreferencesService.leaderKeyPreferenceKey)
    }

    private func storedLeaderPreference() throws -> LeaderKeyPreference {
        let data = try XCTUnwrap(defaults.data(forKey: PreferencesService.leaderKeyPreferenceKey))
        return try JSONDecoder().decode(LeaderKeyPreference.self, from: data)
    }

    private func createSymlinkedConfig(link: URL, target: URL) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType
        else {
            return false
        }
        return type == .typeSymbolicLink
    }
}

private actor ReloadProbe {
    private var reloadCount = 0

    var count: Int {
        reloadCount
    }

    func reload() async -> Bool {
        reloadCount += 1
        return true
    }
}
