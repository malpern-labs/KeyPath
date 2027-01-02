import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class SaveCoordinatorTests: KeyPathTestCase {
    private var tempDir: URL!
    private var configService: ConfigurationService!
    private var coordinator: SaveCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("SaveCoordinatorTests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        configService = ConfigurationService.sessionTestService(
            configDirectory: tempDir.path,
            ruleCollectionStore: .testStore(at: tempDir.appendingPathComponent("RuleCollections.json")),
            customRulesStore: .testStore(at: tempDir.appendingPathComponent("CustomRules.json"))
        )
        coordinator = SaveCoordinator(
            configurationService: configService,
            configFileWatcher: nil
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        coordinator = nil
        configService = nil
        tempDir = nil
        try await super.tearDown()
    }

    /// A rule manager on this test's own files. Another service stands for another process.
    private func makeManager(service: ConfigurationService? = nil) -> RuleCollectionsManager {
        RuleCollectionsManager(
            ruleCollectionStore: .testStore(at: tempDir.appendingPathComponent("RuleCollections.json")),
            customRulesStore: .testStore(at: tempDir.appendingPathComponent("CustomRules.json")),
            configurationService: service ?? configService
        )
    }

    private func configText() throws -> String {
        try String(contentsOfFile: configService.configurationPath, encoding: .utf8)
    }

    /// What the file on disk now sends for a key.
    private func savedOutput(of input: String) throws -> String? {
        try configService.parseConfigurationFromString(configText()).keyMappings.first { $0.input == input }?.action.outputString
    }

    // MARK: - Save Result Contract

    func testMappingSavePreservesAppliedResult() async throws {
        try await assertMappingSave(disposition: .applied)
    }

    func testMappingSavePreservesPendingResult() async throws {
        try await assertMappingSave(disposition: .pending)
    }

    func testMappingSavePreservesRejectedResult() async throws {
        try await assertMappingSave(disposition: .rejected)
    }

    func testMappingSavePreservesFailedResult() async throws {
        try await assertMappingSave(disposition: .failed)
    }

    private func assertMappingSave(
        disposition: ReloadDisposition,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        let manager = makeManager()
        let expected = ReloadResult(
            success: disposition == .applied,
            response: disposition == .applied ? "ok" : nil,
            errorMessage: disposition == .applied ? nil : "injected \(disposition)",
            disposition: disposition
        )
        var contentAtReload: [String] = []
        let result = await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
            do { try contentAtReload.append(self.configText()) } catch { XCTFail("\(error)", file: file, line: line) }
            return contentAtReload.count == 1 ? expected : ReloadResult(success: true, response: "recovered", errorMessage: nil)
        }
        XCTAssertEqual(result.error == nil, result.success, file: file, line: line)
        XCTAssertEqual(result.reloadResult?.success, expected.success, file: file, line: line)
        XCTAssertEqual(result.reloadResult?.response, expected.response, file: file, line: line)
        XCTAssertEqual(result.reloadResult?.errorMessage, expected.errorMessage, file: file, line: line)
        XCTAssertEqual(result.reloadResult?.disposition, disposition, file: file, line: line)
        let saved = disposition == .applied || disposition == .pending
        XCTAssertEqual(result.success, saved, file: file, line: line)
        XCTAssertEqual(contentAtReload.count, saved ? 1 : 2, file: file, line: line)
        XCTAssertNotEqual(contentAtReload.first, original, "The new file must be in place before the reload", file: file, line: line)
        if saved {
            guard case .notAttempted = result.recoveryResult else {
                return XCTFail("Successful saves must not claim recovery", file: file, line: line)
            }
        } else {
            guard case .restoredPreviousRuleState = result.recoveryResult else {
                return XCTFail("Rejected/failed reload must report restored file", file: file, line: line)
            }
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        if saved {
            XCTAssertEqual(content, contentAtReload.first, file: file, line: line)
            XCTAssertEqual(try savedOutput(of: "a"), "c", file: file, line: line)
        } else {
            XCTAssertEqual(contentAtReload.last, original, file: file, line: line)
            XCTAssertEqual(content, original, file: file, line: line)
            XCTAssertTrue(manager.customRules.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("CustomRules.json").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("RuleCollections.json").path))
        }
    }

    func testInvalidSaveHasNoReloadResultAndLeavesFileUntouched() async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        var reloadCount = 0

        let result = await coordinator.saveMapping(input: "a", output: "(no-such-action 1)", ruleCollectionsManager: makeManager()) {
            reloadCount += 1
            return ReloadResult(success: true, response: "ok", errorMessage: nil)
        }

        XCTAssertFalse(result.success)
        XCTAssertNotNil(result.error)
        XCTAssertNil(result.reloadResult)
        guard case .notAttempted = result.recoveryResult else {
            return XCTFail("Validation rejection must not attempt recovery")
        }
        XCTAssertEqual(reloadCount, 0)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
    }

    /// A rule must pass driverless admission, not just Kanata syntax validation.
    /// Fn is a key the session cannot emit (media keys are posted since phase 6).
    func testUnsupportedOutputRejectsBeforePersistingOrReloading() async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let url = URL(fileURLWithPath: configService.configurationPath)
        let originalData = Data(original.utf8)
        try originalData.write(to: url)
        // Preserve unrelated persisted source state too: admission is before the transaction.
        let sidecar = tempDir.appendingPathComponent("review-source-state.json")
        let sidecarData = Data("{\"revision\":7}".utf8)
        try sidecarData.write(to: sidecar)
        let filenamesBefore = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).filter { $0 != ".keypath-rule-write.lock" }.sorted()

        // Prove this is a backend eligibility failure, rather than malformed test input.
        let candidate = "(defcfg)\n(defsrc a)\n(deflayer base fn)"
        let candidateURL = FileManager.default.temporaryDirectory.appendingPathComponent("generated-admission-\(UUID().uuidString).kbd")
        defer { try? FileManager.default.removeItem(at: candidateURL) }
        try candidate.write(to: candidateURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(KanataHostBridge.validateConfig(runtimeHost: SessionBridgeTestFixture.runtimeHost, configPath: candidateURL.path), .valid)

        let manager = makeManager()
        var reloadCount = 0
        let result = await coordinator.saveMapping(input: "a", output: "fn", ruleCollectionsManager: manager) {
            reloadCount += 1
            return ReloadResult(success: true, response: "ok", errorMessage: nil)
        }
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error?.localizedDescription.contains("cannot run this configuration") == true)
        XCTAssertNil(result.reloadResult)
        guard case .notAttempted = result.recoveryResult else {
            return XCTFail("Eligibility rejection must happen before staging or recovery")
        }
        XCTAssertEqual(reloadCount, 0)
        XCTAssertTrue(manager.customRules.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), originalData)
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarData)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: tempDir.path).filter { $0 != ".keypath-rule-write.lock" }.sorted(),
            filenamesBefore,
            "A rejected rule must not leave rule files, transaction journals or backups"
        )
    }

    // MARK: - Save Isolation

    func testOverlappingSavesWaitForPreviousReloadAndRollback() async throws {
        try await assertQueuedSave()
    }

    func testCancelledQueuedSaveDoesNotWriteReloadOrBlockLaterSaves() async throws {
        try await assertQueuedSave(cancelSecond: true)
    }

    private func assertQueuedSave(cancelSecond: Bool = false) async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let manager = makeManager()
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        let firstReloadStarted = expectation(description: "first reload suspended")
        let secondStarted = expectation(description: "second save requested")
        let recorder = SaveStatusRecorder()
        coordinator.delegate = recorder
        var releaseFirst: CheckedContinuation<Void, Never>?
        let coordinator = try XCTUnwrap(coordinator)

        var firstReloadCount = 0
        let first = Task { @MainActor in
            await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
                firstReloadCount += 1
                if firstReloadCount == 1 {
                    await withCheckedContinuation { continuation in
                        releaseFirst = continuation
                        firstReloadStarted.fulfill()
                    }
                    return ReloadResult(success: false, response: nil, errorMessage: "rejected", disposition: .rejected)
                }
                return ReloadResult(success: true, response: "recovered", errorMessage: nil)
            }
        }
        await fulfillment(of: [firstReloadStarted], timeout: 5)
        let firstContent = try configText()
        XCTAssertEqual(try savedOutput(of: "a"), "c")
        let savingCount = recorder.savingCount
        var secondReloadCount = 0
        let second = Task { @MainActor in
            secondStarted.fulfill()
            return await coordinator.saveMapping(input: "a", output: "d", ruleCollectionsManager: manager) {
                secondReloadCount += 1
                return ReloadResult(success: true, response: "ok", errorMessage: nil)
            }
        }
        await fulfillment(of: [secondStarted], timeout: 5)
        XCTAssertEqual(recorder.savingCount, savingCount, "Queued saves must not begin validation, backup, or status updates")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), firstContent)
        if cancelSecond { second.cancel() }
        releaseFirst?.resume()
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertFalse(firstResult.success)
        if cancelSecond {
            XCTAssertFalse(secondResult.success)
            XCTAssertTrue(secondResult.error is CancellationError)
            XCTAssertNil(secondResult.reloadResult)
            XCTAssertEqual(secondReloadCount, 0)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
            let nextResult = await coordinator.saveMapping(input: "a", output: "d", ruleCollectionsManager: manager) {
                ReloadResult(success: true, response: "ok", errorMessage: nil)
            }
            XCTAssertTrue(nextResult.success, "Cancellation must release the operation slot")
        } else {
            XCTAssertTrue(secondResult.success)
            XCTAssertEqual(secondReloadCount, 1)
        }
        XCTAssertEqual(manager.customRules.map(\.action), [.keystroke(key: "d")])
        XCTAssertEqual(try savedOutput(of: "a"), "d")
        // The second save must have backed up the restored original, not the
        // uncommitted first edit.
        let backups = try ConfigBackupManager(configPath: url.path).getAvailableBackups()
            .map { try String(contentsOfFile: $0.fullPath, encoding: .utf8) }
        XCTAssertEqual(backups, [original, original])
    }

    func testRejectedSaveRestoresLatestFileRatherThanStaleParsedCache() async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        _ = await configService.current() // Deliberately prime the older parsed cache.
        let peer = ConfigurationService.sessionTestService(configDirectory: tempDir.path)
        let first = await SaveCoordinator(configurationService: peer)
            .saveMapping(input: "a", output: "c", ruleCollectionsManager: makeManager(service: peer)) {
                ReloadResult(success: true, response: "ok", errorMessage: nil)
            }
        XCTAssertTrue(first.success)
        let accepted = try configText()
        let cached = await configService.current()
        XCTAssertNotEqual(cached.content, accepted, "This service must still hold the older file")
        let second = await coordinator.saveMapping(input: "a", output: "d", ruleCollectionsManager: makeManager()) {
            // A separate backup request must not replace this save's snapshot.
            self.coordinator.backupCurrentConfig("unrelated backup")
            return ReloadResult(success: false, response: nil, errorMessage: "rejected", disposition: .rejected)
        }
        XCTAssertFalse(second.success)
        XCTAssertEqual(second.reloadResult?.disposition, .rejected)
        XCTAssertEqual(try configText(), accepted)
    }

    func testReentrantReloadSaveAndRestoreFailWithoutBlockingOuterSave() async throws {
        let original = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        let coordinator = try XCTUnwrap(coordinator)
        await coordinator.ensureBackupExists() // As at launch.
        let manager = makeManager()
        let outer = await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
            let nested = await coordinator.saveMapping(input: "a", output: "d", ruleCollectionsManager: manager) {
                XCTFail("Recursive save must not reach reload")
                return ReloadResult(success: true, response: "ok", errorMessage: nil)
            }
            XCTAssertFalse(nested.success)
            XCTAssertNil(nested.reloadResult)
            XCTAssertTrue(nested.error?.localizedDescription.contains("recursively") == true)
            do {
                try await coordinator.restoreLastGoodConfig()
                XCTFail("Recursive restoration must fail rather than queue behind itself")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("recursively"))
            }
            return ReloadResult(success: true, response: "ok", errorMessage: nil)
        }
        XCTAssertTrue(outer.success)
        XCTAssertEqual(manager.customRules.map(\.action), [.keystroke(key: "c")])
        XCTAssertEqual(try savedOutput(of: "a"), "c")
        try await coordinator.restoreLastGoodConfig()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
    }

    func testMappingCancellationRestoresSourcesAndRunsUncancelledRecovery() async throws {
        let manager = makeManager()
        manager.customRules = [manager.makeCustomRule(input: "a", output: "b")]
        try await configService.saveRuleState(ruleCollections: [], customRules: manager.customRules,
                                              collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore)
        let before = try ruleFiles()
        let oldRules = manager.customRules
        var reloadCount = 0
        var operation: Task<KeyPathAppKit.SaveResult, Never>?
        operation = Task { @MainActor in
            await self.coordinator.saveMapping(input: "c", output: "d", ruleCollectionsManager: manager) {
                reloadCount += 1
                if reloadCount == 1 { operation?.cancel() }
                else {
                    XCTAssertFalse(Task.isCancelled, "Recovery must survive caller cancellation")
                    do {
                        let restored = try self.ruleFiles()
                        XCTAssertEqual(restored, before)
                    } catch { XCTFail("Recovery files unavailable: \(error)") }
                }
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
        }
        let result = await operation!.value
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error is CancellationError)
        XCTAssertEqual(reloadCount, 2)
        XCTAssertEqual(try ruleFiles(), before)
        XCTAssertEqual(manager.customRules.map(\.id), oldRules.map(\.id))
        guard case let .restoredPreviousRuleState(recovery) = result.recoveryResult else { return XCTFail("Missing complete recovery") }
        XCTAssertEqual(recovery?.disposition, .applied)
    }

    func testMappingExternalEditPreservesJournalAndDoesNotRegenerateSnapshot() async throws {
        let manager = makeManager()
        try await configService.saveRuleState(ruleCollections: [], customRules: [],
                                              collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore)
        var reloads = 0
        var externalRevision: [String: Data]?
        let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
            reloads += 1
            do {
                try "external edit".write(toFile: self.configService.configurationPath, atomically: true, encoding: .utf8)
                externalRevision = try self.ruleFiles()
            } catch { XCTFail("Could not inject external edit: \(error)") }
            return ReloadResult(success: false, response: nil, errorMessage: "rejected", disposition: .rejected)
        }
        XCTAssertFalse(result.success)
        XCTAssertEqual(reloads, 1, "Do not reload a conflicted revision as recovery")
        guard case .ruleStateRecoveryFailed = result.recoveryResult else { return XCTFail("Missing recovery conflict") }
        XCTAssertEqual(try ruleFiles(), externalRevision)
        XCTAssertTrue(manager.customRules.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: RecoverableRuleWrite.journalURL(tempDir).path))
    }

    func testMappingRetainsExistingCollectionConflictChoiceBeforeSingleReload() async {
        let manager = makeManager()
        var first = RuleCollection(name: "First", summary: "First", category: .custom,
                                   mappings: [KeyMapping(input: "a", action: .keystroke(key: "b")),
                                              KeyMapping(input: "a", action: .keystroke(key: "b"))], isEnabled: true)
        first.configuration = .tapHoldPicker(TapHoldPickerConfig(inputKey: "a", tapOptions: [], holdOptions: [], selectedTapOutput: "b", selectedHoldOutput: "lctl"))
        var second = RuleCollection(name: "Second", summary: "Second", category: .custom, mappings: [], isEnabled: true)
        second.configuration = .tapHoldPicker(TapHoldPickerConfig(inputKey: "a", tapOptions: [], holdOptions: [], selectedTapOutput: "c", selectedHoldOutput: "lalt"))
        manager.ruleCollections = [first, second]
        // Admission reloads the durable revision before resolving conflicts.
        // Seed that revision so this test exercises its intended conflict path.
        try? await manager.ruleCollectionStore.saveCollections([first, second])
        var choices = 0
        manager.onMappingConflictResolution = { _ in
            choices += 1
            return second.id
        }
        var reloads = 0
        let result = await coordinator.saveMapping(input: "d", output: "e", ruleCollectionsManager: manager) {
            reloads += 1
            return ReloadResult(success: true, response: nil, errorMessage: nil)
        }
        XCTAssertTrue(result.success)
        XCTAssertEqual(choices, 1)
        XCTAssertEqual(manager.ruleCollections.first?.mappings, first.mappings, "Settling a clash deletes no rules")
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(manager.ruleCollections.first { $0.id == second.id }?.isEnabled, false)
        let stored = await manager.ruleCollectionStore.loadCollections()
        XCTAssertEqual(stored.first { $0.id == second.id }?.isEnabled, false)
    }

    private func ruleFiles() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: ["keypath.kbd", "RuleCollections.json", "CustomRules.json"].map {
            try ($0, Data(contentsOf: tempDir.appendingPathComponent($0)))
        })
    }

    // MARK: - Rollback Fallback Tests

    func testMappingSaveRestoresExactEmptyFileAndSources() async throws {
        try await assertRecoveryOutcome(blockWrites: false)
    }

    func testMappingSaveReportsJournalRecoveryFailureAndReleasesOperation() async throws {
        try await assertRecoveryOutcome(blockWrites: true)
    }

    private func assertRecoveryOutcome(blockWrites: Bool) async throws {
        let original = blockWrites ? "(defcfg)\n(defsrc a)\n(deflayer base b)" : ""
        let url = URL(fileURLWithPath: configService.configurationPath)
        try original.write(to: url, atomically: true, encoding: .utf8)
        let manager = makeManager()
        var reloadCount = 0
        let reload: () async -> ReloadResult = {
            reloadCount += 1
            if blockWrites {
                // Replace this test's directory with a regular file. Both recovery
                // writes must fail, without relying on permissions or real services.
                do {
                    try FileManager.default.removeItem(at: self.tempDir)
                    try "blocked".write(to: self.tempDir, atomically: true, encoding: .utf8)
                } catch {
                    XCTFail("Could not inject write failure: \(error)")
                }
            }
            return ReloadResult(success: false, response: nil, errorMessage: "injected rejection", disposition: .rejected)
        }
        let result = await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager, reloadHandler: reload)
        XCTAssertFalse(result.success)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.reloadResult?.errorMessage, "injected rejection")
        XCTAssertEqual(result.reloadResult?.disposition, .rejected)
        XCTAssertTrue(result.error?.localizedDescription.contains("Recovery needs attention") == true)
        XCTAssertTrue(manager.customRules.isEmpty)
        if blockWrites {
            XCTAssertEqual(reloadCount, 1)
            guard case .ruleStateRecoveryFailed = result.recoveryResult else { return XCTFail("Missing journal recovery failure") }
            XCTAssertEqual(try String(contentsOf: tempDir, encoding: .utf8), "blocked")
            try FileManager.default.removeItem(at: tempDir)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try original.write(to: url, atomically: true, encoding: .utf8)
            let next = await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
                ReloadResult(success: true, response: "ok", errorMessage: nil)
            }
            XCTAssertTrue(next.success, "Failed recovery must release the save operation")
            XCTAssertEqual(try savedOutput(of: "a"), "c")
        } else {
            XCTAssertEqual(reloadCount, 2)
            guard case let .restoredPreviousRuleState(recoveryReload) = result.recoveryResult else { return XCTFail("Missing exact rule revision recovery") }
            XCTAssertEqual(recoveryReload?.disposition, .rejected)
            XCTAssertEqual(try configText(), original)
        }
    }

    func testExplicitRestorePreservesBothFailuresWhenFallbackCannotBeWritten() async throws {
        coordinator.backupCurrentConfig("(defcfg)\n(defsrc a)\n(deflayer base b)")
        try await assertExplicitRestoreFailure(hasBackup: true)
    }

    func testExplicitRestorePreservesMissingBackupWhenFallbackCannotBeWritten() async throws {
        try await assertExplicitRestoreFailure(hasBackup: false)
    }

    private func assertExplicitRestoreFailure(hasBackup: Bool) async throws {
        try FileManager.default.removeItem(at: tempDir)
        try "blocked".write(to: tempDir, atomically: true, encoding: .utf8)
        do {
            try await coordinator.restoreLastGoodConfig()
            XCTFail("Explicit restore must continue to throw on total recovery failure")
        } catch {
            let recoveryError = try XCTUnwrap(error as? SaveRecoveryError)
            XCTAssertEqual(recoveryError.backupError != nil, hasBackup)
            XCTAssertFalse(recoveryError.fallbackError.localizedDescription.isEmpty)
            XCTAssertEqual(recoveryError.localizedDescription, recoveryError.fallbackError.localizedDescription)
        }
    }

    func testRestoreLastGoodConfig_WritesMinimalSafeConfig_WhenNoBackupExists() async throws {
        // No backup has been set (lastGoodConfig is nil).
        // restoreLastGoodConfig should fall back to writing a minimal safe config.
        XCTAssertFalse(coordinator.hasBackup(), "Should have no backup initially")

        let recovery = try await coordinator.restoreLastGoodConfig()
        guard case let .wroteMinimalSafeConfig(backupError) = recovery else {
            return XCTFail("No backup must report minimal config fallback")
        }
        XCTAssertNil(backupError, "A missing backup is distinct from a failed backup write")

        // Verify the safe config was written
        let configPath = configService.configurationPath
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: configPath),
            "Safe config file should exist after rollback fallback"
        )

        let content = try String(contentsOfFile: configPath, encoding: .utf8)
        XCTAssertTrue(content.contains("(defcfg"), "Safe config should contain defcfg")
        XCTAssertTrue(content.contains("(defsrc)"), "Safe config should contain defsrc")
        XCTAssertTrue(content.contains("(deflayer base)"), "Safe config should contain deflayer")
    }

    func testRestoreLastGoodConfig_RestoresBackup_WhenBackupExists() async throws {
        let backupContent = "(defcfg)\n(defsrc tab)\n(deflayer base esc)"
        coordinator.backupCurrentConfig(backupContent)

        XCTAssertTrue(coordinator.hasBackup(), "Should have backup after setting one")

        try await coordinator.restoreLastGoodConfig()

        let configPath = configService.configurationPath
        let content = try String(contentsOfFile: configPath, encoding: .utf8)
        XCTAssertEqual(content, backupContent, "Should restore the backup content")
    }

    func testEnsureBackupExists_LoadsCurrentConfig() async throws {
        // Write a config to disk first
        let existingConfig = "(defcfg)\n(defsrc a)\n(deflayer base b)"
        let configPath = configService.configurationPath
        try existingConfig.write(
            to: URL(fileURLWithPath: configPath),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertFalse(coordinator.hasBackup(), "Should have no backup initially")

        await coordinator.ensureBackupExists()

        XCTAssertTrue(coordinator.hasBackup(), "Should have backup after ensureBackupExists")
    }
}

@MainActor
private final class SaveStatusRecorder: SaveCoordinatorDelegate {
    var savingCount = 0

    func saveStatusDidChange(_ status: SaveStatus) {
        if case .saving = status { savingCount += 1 }
    }

    func configDidUpdate(mappings _: [KeyMapping]) {}
}
