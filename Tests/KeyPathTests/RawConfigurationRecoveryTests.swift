import Foundation
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// The journal for a write of `keypath.kbd` alone. `saveConfiguration` uses it today, through
/// the command line's apply, and older versions used it to save the whole text. A write that
/// either left half done must be put back.
@MainActor
final class RawConfigurationRecoveryTests: KeyPathTestCase {
    private var directory: URL!
    private var service: ConfigurationService!
    private var coordinator: SaveCoordinator!
    private let original = ";; handwritten comment\n(defcfg)\n(defsrc a)\n(deflayer base b)\n"
    private let proposed = "(defcfg)\n(defsrc a)\n(deflayer base c)\n"
    private var config: URL {
        directory.appendingPathComponent("keypath.kbd")
    }

    private var journal: URL {
        RecoverableRuleWrite.journalURL(directory, scope: .rawConfig)
    }

    override func setUp() async throws {
        try await super.setUp()
        try SessionBridgeTestFixture.requireAvailable()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try original.write(to: config, atomically: true, encoding: .utf8)
        service = ConfigurationService.sessionTestService(configDirectory: directory.path,
                                                          ruleCollectionStore: .testStore(at: directory.appendingPathComponent("RuleCollections.json")),
                                                          customRulesStore: .testStore(at: directory.appendingPathComponent("CustomRules.json")))
        coordinator = SaveCoordinator(configurationService: service)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: ConfigurationOperationGate.lockFileURL(for: directory))
        coordinator = nil
        service = nil
        directory = nil
        try await super.tearDown()
    }

    private static func reload(_ disposition: ReloadDisposition) -> ReloadResult {
        ReloadResult(success: disposition == .applied, response: nil, errorMessage: "injected \(disposition)", disposition: disposition)
    }

    /// Leave what the older version left: its journal, and the new text in the file.
    private func interruptRawWrite() throws {
        _ = try RecoverableRuleWrite.stage(
            files: ["config": config], contents: ["config": Data(proposed.utf8)],
            directory: directory, scope: .rawConfig, expectedBefore: ["config": Data(original.utf8)]
        )
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), proposed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
    }

    private func manager() -> RuleCollectionsManager {
        RuleCollectionsManager(
            ruleCollectionStore: .testStore(at: directory.appendingPathComponent("RuleCollections.json")),
            customRulesStore: .testStore(at: directory.appendingPathComponent("CustomRules.json")),
            configurationService: service
        )
    }

    /// An app rule save that recovers first, then is cancelled before it changes anything.
    private func cancelledSave(
        _ owner: SaveCoordinator, beforeCancelling: @escaping @MainActor @Sendable () -> Void = {},
        reloadHandler: @escaping @MainActor @Sendable () async -> ReloadResult
    ) async -> KeyPathAppKit.SaveResult {
        await owner.saveAppKeymaps(store: AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")), mutate: { _ in
            beforeCancelling()
            throw CancellationError()
        }, reloadHandler: reloadHandler)
    }

    func testInterruptedRawWriteRecoversBeforeARefusedRuleSave() async throws {
        try interruptRawWrite()
        var reloads = 0
        let result = await coordinator.saveMapping(input: "", output: "c", ruleCollectionsManager: manager()) {
            reloads += 1
            XCTAssertEqual(try? String(contentsOf: self.config, encoding: .utf8), self.original)
            return Self.reload(.applied)
        }
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.error?.localizedDescription.contains("Input and output are required"), true)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testInterruptedRawWriteRecoversBeforeAppMutation() async throws {
        try interruptRawWrite()
        var reloads = 0
        let result = await cancelledSave(coordinator, beforeCancelling: { XCTAssertEqual(reloads, 1) }) {
            reloads += 1
            XCTAssertEqual(try? String(contentsOf: self.config, encoding: .utf8), self.original)
            return Self.reload(.pending)
        }
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error is CancellationError)
        XCTAssertEqual(reloads, 1)
    }

    func testFreshServiceRecoversInterruptedRawWriteBeforeEditing() async throws {
        try interruptRawWrite()
        let fresh = ConfigurationService.sessionTestService(configDirectory: directory.path,
                                                            ruleCollectionStore: .testStore(at: directory.appendingPathComponent("RuleCollections.json")),
                                                            customRulesStore: .testStore(at: directory.appendingPathComponent("CustomRules.json")))
        var reloads = 0
        let result = await cancelledSave(SaveCoordinator(configurationService: fresh), beforeCancelling: {
            XCTAssertEqual(try? String(contentsOf: self.config, encoding: .utf8), self.original)
        }) {
            reloads += 1
            return Self.reload(.applied)
        }
        XCTAssertFalse(result.success)
        XCTAssertEqual(reloads, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testStartupBackupCapturesRecoveredOriginal() async throws {
        try interruptRawWrite()
        await coordinator.ensureBackupExists()
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        try proposed.write(to: config, atomically: true, encoding: .utf8)
        _ = try await coordinator.restoreLastGoodConfig()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), original)
    }

    func testExplicitRestoreResolvesPendingRawJournalBeforeWritingBackup() async throws {
        let backup = "(defcfg)\n(defsrc a)\n(deflayer base z)\n"
        coordinator.backupCurrentConfig(backup)
        try interruptRawWrite()
        _ = try await coordinator.restoreLastGoodConfig()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), backup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        var reloads = 0
        let next = await cancelledSave(coordinator) {
            reloads += 1
            XCTAssertEqual(try? String(contentsOf: self.config, encoding: .utf8), backup)
            return Self.reload(.applied)
        }
        XCTAssertFalse(next.success)
        XCTAssertEqual(reloads, 1)
    }

    func testExplicitRestorePreservesUnreadablePendingJournal() async throws {
        try interruptRawWrite()
        let corrupt = Data("invalid journal".utf8)
        try corrupt.write(to: journal)
        coordinator.backupCurrentConfig(original)
        do {
            _ = try await coordinator.restoreLastGoodConfig()
            XCTFail("Explicit restore must not bypass a corrupt pending journal")
        } catch {}
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), proposed)
        XCTAssertEqual(try Data(contentsOf: journal), corrupt)
    }

    func testRejectedRecoveryIsRetriedByTheNextSaveOwner() async throws {
        try interruptRawWrite()
        var reloads = 0
        let refused = await cancelledSave(coordinator, beforeCancelling: { XCTFail("Must not edit while recovery is rejected") }) {
            reloads += 1
            return Self.reload(.rejected)
        }
        XCTAssertFalse(refused.success)
        XCTAssertTrue(refused.error?.localizedDescription.contains("Recovered files could not be applied") == true)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        let next = await cancelledSave(SaveCoordinator(configurationService: service), beforeCancelling: { XCTAssertEqual(reloads, 2) }) {
            reloads += 1
            return Self.reload(.applied)
        }
        XCTAssertFalse(next.success)
        XCTAssertTrue(next.error is CancellationError)
        XCTAssertEqual(reloads, 2)
    }
}
