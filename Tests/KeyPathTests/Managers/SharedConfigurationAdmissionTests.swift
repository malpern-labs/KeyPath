import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class SharedConfigurationAdmissionTests: KeyPathTestCase {
    /// How long to wait for a step that normally takes milliseconds. A passing test never
    /// waits this long; 5 seconds was not enough on a Mac running other builds (load 480).
    private static let patience: TimeInterval = 60

    func testCollectionEditWaitsBeforeMutatingDuringAnotherSavesRollback() async throws {
        try await withFixture { service, manager, coordinator in
            let entered = self.expectation(description: "first reload entered")
            let started = self.expectation(description: "collection edit requested")
            var resume: CheckedContinuation<Void, Never>?
            let recovering = self.expectation(description: "recovery reload entered")
            var resumeRecovery: CheckedContinuation<Void, Never>?
            var reloads = 0
            let first = Task { @MainActor in
                await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                    reloads += 1
                    if reloads == 1 {
                        await withCheckedContinuation { continuation in
                            resume = continuation
                            entered.fulfill()
                        }
                        return ReloadResult(success: false, response: nil, errorMessage: "reject", disposition: .rejected)
                    }
                    await withCheckedContinuation { continuation in
                        resumeRecovery = continuation
                        recovering.fulfill()
                    }
                    return ReloadResult(success: true, response: "recovered", errorMessage: nil)
                }
            }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let rule = manager.makeCustomRule(input: "s", output: "c")
            let second = Task { @MainActor in
                started.fulfill()
                return await manager.saveCustomRule(rule)
            }
            await self.fulfillment(of: [started], timeout: Self.patience)
            XCTAssertEqual(manager.customRules.map(\.input), ["a"], "Queued edits must not stage state before admission")
            resume?.resume()
            await self.fulfillment(of: [recovering], timeout: Self.patience)
            XCTAssertEqual(manager.customRules.map(\.input), ["a"], "Queued mutation must also wait for runtime recovery")
            resumeRecovery?.resume()
            let firstResult = await first.value
            let secondResult = await second.value
            XCTAssertFalse(firstResult.success)
            XCTAssertEqual(reloads, 2)
            XCTAssertTrue(secondResult)
            XCTAssertEqual(manager.customRules.map(\.id), [rule.id])
            let stored = await manager.customRulesStore.loadRules()
            XCTAssertEqual(stored.map(\.id), [rule.id])
            let committed = await service.current()
            XCTAssertEqual(try String(contentsOfFile: service.configurationPath, encoding: .utf8), committed.content)
        }
    }

    /// Each save opened a lock file before taking its place, so a second choice for a key could be
    /// saved first, and the older one then replaced it.
    func testSavesRunInTheOrderTheyWereAskedFor() async throws {
        try await withFixture { service, _, _ in
            var order: [Int] = []
            let asked = (0 ..< 200).map { number in
                Task.immediate { @MainActor in
                    try await service.operationGate.withOperation { @MainActor _ in order.append(number) }
                }
            }
            for task in asked {
                try await task.value
            }
            XCTAssertEqual(order, Array(0 ..< 200))
        }
    }

    /// One that gives up while it is waiting lets the next one in.
    func testACancelledSaveGivesUpItsPlace() async throws {
        try await withFixture { service, _, _ in
            var order: [Int] = []
            let asked = (0 ..< 40).map { number in
                Task.immediate { @MainActor in
                    try await service.operationGate.withOperation { @MainActor _ in order.append(number) }
                }
            }
            for (number, task) in asked.enumerated() where number % 2 == 1 {
                task.cancel()
            }
            for task in asked {
                _ = await task.result
            }
            XCTAssertEqual(order, Array(stride(from: 0, to: 40, by: 2)))
            try await service.operationGate.withOperation { _ in }
        }
    }

    func testReloadCallbackCannotReenterCollectionMutation() async throws {
        try await withFixture { _, manager, coordinator in
            var errors: [String] = []
            manager.onError = { errors.append($0) }
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                let rule = manager.makeCustomRule(input: "s", output: "c")
                let nested = await manager.saveCustomRule(rule)
                XCTAssertFalse(nested)
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            XCTAssertEqual(manager.customRules.map(\.input), ["a"])
            XCTAssertTrue(errors.contains { $0.contains("recursively") })
        }
    }

    func testQueuedCollectionCancellationDoesNotStageOrPersistRule() async throws {
        try await withFixture { service, manager, _ in
            let entered = self.expectation(description: "gate occupied")
            let started = self.expectation(description: "edit requested")
            var resume: CheckedContinuation<Void, Never>?
            let holder = Task { @MainActor in
                try await service.operationGate.withOperation { @MainActor _ in
                    await withCheckedContinuation { continuation in
                        resume = continuation
                        entered.fulfill()
                    }
                }
            }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let rule = manager.makeCustomRule(input: "a", output: "c")
            let edit = Task { @MainActor in
                started.fulfill()
                return await manager.saveCustomRule(rule)
            }
            await self.fulfillment(of: [started], timeout: Self.patience)
            edit.cancel()
            resume?.resume()
            try await holder.value
            let saved = await edit.value
            XCTAssertFalse(saved)
            XCTAssertTrue(manager.customRules.isEmpty)
            let stored = await manager.customRulesStore.loadRules()
            XCTAssertTrue(stored.isEmpty)
        }
    }

    func testTwoCoordinatorsShareAdmissionAcrossRejectedReload() async throws {
        try await withFixture { service, manager, firstCoordinator in
            let secondCoordinator = SaveCoordinator(configurationService: service)
            let entered = self.expectation(description: "first reload entered")
            let started = self.expectation(description: "second save requested")
            var resume: CheckedContinuation<Void, Never>?
            var secondReloaded = false
            var reloads = 0
            let first = Task { @MainActor in
                await firstCoordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                    reloads += 1
                    if reloads == 1 {
                        await withCheckedContinuation { continuation in
                            resume = continuation
                            entered.fulfill()
                        }
                        return ReloadResult(success: false, response: nil, errorMessage: "reject", disposition: .rejected)
                    }
                    XCTAssertFalse(secondReloaded, "The other coordinator must wait through recovery")
                    return ReloadResult(success: true, response: "recovered", errorMessage: nil)
                }
            }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let second = Task { @MainActor in
                started.fulfill()
                return await secondCoordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
                    secondReloaded = true
                    return ReloadResult(success: true, response: nil, errorMessage: nil)
                }
            }
            await self.fulfillment(of: [started], timeout: Self.patience)
            XCTAssertFalse(secondReloaded)
            resume?.resume()
            let rejected = await first.value
            let accepted = await second.value
            XCTAssertFalse(rejected.success)
            XCTAssertEqual(reloads, 2)
            XCTAssertTrue(accepted.success)
            XCTAssertEqual(try self.savedOutput(of: "a", in: service), "c")
        }
    }

    func testExplicitNestedPermitAndStalePermit() async throws {
        let gate = ConfigurationOperationGate()
        var previous: ConfigurationOperationGate.Permit?
        let value = try await gate.withOperation { @MainActor permit in
            previous = permit
            return try await gate.withOperation(using: permit) { _ in 7 }
        }
        XCTAssertEqual(value, 7)
        do {
            _ = try await gate.withOperation(using: XCTUnwrap(previous)) { _ in 8 }
            XCTFail("A finished operation must not authorize later nested writes")
        } catch ConfigurationOperationGate.Failure.invalidPermit {
            // Expected.
        }
        let next = try await gate.withOperation { _ in 9 }
        XCTAssertEqual(next, 9)
    }

    func testReloadCallbackCannotInstallVisualOnlyPackMetadata() async throws {
        try await withFixture { service, manager, coordinator in
            let pack = Pack(id: "test.admission.visual", version: "1", name: "Visual",
                            tagline: "", shortDescription: "", longDescription: "",
                            category: "Test", iconSymbol: "testtube.2", bindings: [], visualOnly: true)
            let tracker = InstalledPackTracker(fileURL: URL(fileURLWithPath: service.configurationPath)
                .deletingLastPathComponent().appendingPathComponent("installed-packs.json"))
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                do {
                    _ = try await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: tracker)
                    XCTFail("A callback must not mutate pack metadata inside another save")
                } catch ConfigurationOperationGate.Failure.recursiveOperation {
                    // Expected before any tracker mutation.
                } catch {
                    XCTFail("Unexpected failure: \(error)")
                }
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            let record = await tracker.record(for: pack.id)
            XCTAssertNil(record)
        }
    }

    func testReloadCallbackCannotReplaceManagerStateThroughBootstrap() async throws {
        try await withFixture { _, manager, coordinator in
            var errors: [String] = []
            manager.onError = { errors.append($0) }
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                await manager.bootstrap()
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            XCTAssertTrue(manager.ruleCollections.isEmpty)
            XCTAssertTrue(errors.contains { $0.contains("recursively") })
        }
    }

    func testCancelledPackInstallDoesNotWriteMetadata() async throws {
        try await withFixture { service, manager, _ in
            let pack = Pack(id: "test.admission.cancelled", version: "1", name: "Cancelled",
                            tagline: "", shortDescription: "", longDescription: "",
                            category: "Test", iconSymbol: "testtube.2", bindings: [], visualOnly: true)
            let tracker = InstalledPackTracker(fileURL: URL(fileURLWithPath: service.configurationPath)
                .deletingLastPathComponent().appendingPathComponent("installed-packs.json"))
            let entered = self.expectation(description: "gate occupied")
            var resume: CheckedContinuation<Void, Never>?
            let holder = Task { @MainActor in
                try await service.operationGate.withOperation { @MainActor _ in
                    await withCheckedContinuation { continuation in
                        resume = continuation
                        entered.fulfill()
                    }
                }
            }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let install = Task { @MainActor in
                try await PackInstaller.testInstaller().install(pack, manager: manager, installedPackTracker: tracker)
            }
            install.cancel()
            resume?.resume()
            try await holder.value
            do {
                _ = try await install.value
                XCTFail("Cancelled admission must not install a pack")
            } catch is CancellationError {
                // Expected.
            }
            let record = await tracker.record(for: pack.id)
            XCTAssertNil(record)
        }
    }

    func testReloadCallbackCannotRegenerateConfigurationDirectly() async throws {
        try await withFixture { service, manager, coordinator in
            var staged: [String] = []
            service.onWillStageConfigurationWrite = { staged.append($0) }
            var extraReloads = 0
            manager.onRulesChanged = {
                extraReloads += 1
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                let regenerated = await manager.regenerateConfigFromCollections()
                XCTAssertFalse(regenerated)
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            XCTAssertEqual(extraReloads, 0)
            XCTAssertEqual(staged.count, 1, "Only the save itself may write the file")
            XCTAssertEqual(try String(contentsOfFile: service.configurationPath, encoding: .utf8), staged.first)
        }
    }

    func testReloadCallbackCannotRestoreAnUnrelatedRuleSnapshot() async throws {
        try await withFixture { _, manager, coordinator in
            let rule = manager.makeCustomRule(input: "s", output: "c")
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                let restored = await manager.rollbackToSnapshot(.init(collections: [], customRules: [rule]), userMessage: "Restored")
                XCTAssertFalse(restored)
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            XCTAssertEqual(manager.customRules.map(\.input), ["a"])
        }
    }

    /// The save's own alert and the validation sheet used to say the same thing,
    /// one on top of the other. A file edited by hand has only the sheet.
    func testARefusedConfigurationIsShownOnce() async throws {
        try await withFixture { service, manager, _ in
            var sheets: [[String]] = []
            var alerts: [String] = []
            service.announceValidationFailure = { errors, _ in sheets.append(errors) }
            manager.onError = { alerts.append($0) }

            let saved = await manager.saveCustomRule(manager.makeCustomRule(input: "a", output: "(no-such-action 1)"))
            XCTAssertFalse(saved)
            XCTAssertEqual(alerts.count, 1)
            XCTAssertTrue(alerts.first?.hasPrefix("Configuration validation failed") == true, alerts.first ?? "")
            XCTAssertEqual(sheets, [])

            let edited = await service.validateConfiguration("(defcfg)\n(defsrc a)\n(deflayer base (no-such-action 1))")
            XCTAssertFalse(edited.isValid)
            XCTAssertEqual(sheets.count, 1)
            XCTAssertEqual(alerts.count, 1)
        }
    }

    func testStandalonePersistenceHoldsAdmissionThroughReload() async throws {
        try await withFixture { _, manager, _ in
            let entered = self.expectation(description: "standalone reload entered")
            let started = self.expectation(description: "collection edit requested")
            var resume: CheckedContinuation<Void, Never>?
            var reloads = 0
            manager.onRulesChanged = {
                reloads += 1
                if reloads == 1 {
                    await withCheckedContinuation { continuation in
                        resume = continuation
                        entered.fulfill()
                    }
                }
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            let first = Task { @MainActor in await manager.persistRules() }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let rule = manager.makeCustomRule(input: "a", output: "c")
            let second = Task { @MainActor in
                started.fulfill()
                return await manager.saveCustomRule(rule)
            }
            await self.fulfillment(of: [started], timeout: Self.patience)
            XCTAssertTrue(manager.customRules.isEmpty)
            resume?.resume()
            let persisted = await first.value
            let saved = await second.value
            XCTAssertTrue(persisted.didPersist)
            XCTAssertTrue(saved)
            XCTAssertEqual(manager.customRules.map(\.id), [rule.id])
            XCTAssertEqual(reloads, 2)
        }
    }

    func testReloadCallbackCannotUseDirectServiceWriters() async throws {
        try await withFixture { service, manager, coordinator in
            var saved: String?
            let replacement = "(defcfg)\n(defsrc a)\n(deflayer base c)"
            let attempts: [(String, @MainActor () async throws -> Void)] = [
                ("collections", { try await service.saveConfiguration(ruleCollections: []) }),
                ("legacy mapping", { try await service.saveConfiguration(input: "a", output: "c") }),
                ("raw restore", { try await service.writeConfigurationContent(replacement) }),
                ("safe fallback", { _ = try await service.backupFailedConfigAndApplySafe(failedConfig: "(invalid", mappings: []) }),
                ("initial creation", { try await service.createInitialConfigIfNeeded() }),
                ("journal recovery", {
                    try await service.recoverPendingRuleWrite(collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore)
                }),
                ("rule write", {
                    try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: manager.ruleCollectionStore, customStore: manager.customRulesStore)
                }),
            ]
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                saved = try? String(contentsOfFile: service.configurationPath, encoding: .utf8)
                for (name, attempt) in attempts {
                    do {
                        try await attempt()
                        XCTFail("Callback writer entered: \(name)")
                    } catch ConfigurationOperationGate.Failure.recursiveOperation {
                        // Each public entry refuses before writing or notifying.
                    } catch {
                        XCTFail("Unexpected \(name) failure: \(error)")
                    }
                }
                return ReloadResult(success: true, response: nil, errorMessage: nil)
            }
            XCTAssertTrue(result.success)
            XCTAssertNotNil(saved)
            XCTAssertEqual(try String(contentsOfFile: service.configurationPath, encoding: .utf8), saved)
            XCTAssertEqual(try self.savedOutput(of: "a", in: service), "b")
            XCTAssertFalse(FileManager.default.fileExists(atPath: service.configDirectory + "/backups"))
        }
    }

    func testDirectServiceSaveRetainsAdmissionThroughObserverCallbacks() async throws {
        try await withFixture { service, manager, coordinator in
            let entered = self.expectation(description: "service observer entered")
            let started = self.expectation(description: "coordinator save requested")
            var resume: CheckedContinuation<Void, Never>?
            var observed = 0
            let observation = service.observe { @MainActor _ in
                observed += 1
                guard observed == 1 else { return } // The second save is observed too.
                await withCheckedContinuation { continuation in
                    resume = continuation
                    entered.fulfill()
                }
            }
            defer { observation.cancel() }
            let first = Task { @MainActor in try await service.saveConfiguration(ruleCollections: []) }
            await self.fulfillment(of: [entered], timeout: Self.patience)
            let firstContent = try String(contentsOfFile: service.configurationPath, encoding: .utf8)
            let second = Task { @MainActor in
                started.fulfill()
                return await coordinator.saveMapping(input: "a", output: "c", ruleCollectionsManager: manager) {
                    ReloadResult(success: true, response: nil, errorMessage: nil)
                }
            }
            await self.fulfillment(of: [started], timeout: Self.patience)
            XCTAssertEqual(try String(contentsOfFile: service.configurationPath, encoding: .utf8), firstContent)
            resume?.resume()
            try await first.value
            let result = await second.value
            XCTAssertTrue(result.success)
            XCTAssertEqual(try self.savedOutput(of: "a", in: service), "c")
        }
    }

    func testRejectedSaveWithMissingFileKeepsTheStoredRules() async throws {
        try await withFixture { service, manager, coordinator in
            let rule = manager.makeCustomRule(input: "f13", output: "f14")
            try await manager.customRulesStore.saveRules([rule])
            try FileManager.default.removeItem(atPath: service.configurationPath)
            let result = await coordinator.saveMapping(input: "a", output: "b", ruleCollectionsManager: manager) {
                ReloadResult(success: false, response: nil, errorMessage: "reject", disposition: .rejected)
            }
            XCTAssertFalse(result.success)
            XCTAssertEqual(manager.customRules.map(\.id), [rule.id])
            let stored = try await manager.customRulesStore.loadForMutation()
            XCTAssertEqual(stored.map(\.id), [rule.id])
            XCTAssertFalse(FileManager.default.fileExists(atPath: service.configurationPath))
            _ = await service.current() // Writes the missing file from the stored rules.
            XCTAssertEqual(try self.savedOutput(of: "f13", in: service), "f14")
            XCTAssertNil(try self.savedOutput(of: "a", in: service), "The rejected rule must not come back")
        }
    }

    /// What the file on disk now sends for a key.
    private func savedOutput(of input: String, in service: ConfigurationService) throws -> String? {
        let content = try String(contentsOfFile: service.configurationPath, encoding: .utf8)
        return try service.parseConfigurationFromString(content).keyMappings.first { $0.input == input }?.action.outputString
    }

    private func withFixture(
        _ body: @MainActor (ConfigurationService, RuleCollectionsManager, SaveCoordinator) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "SharedAdmissionTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        try "(defcfg)\n(defsrc a)\n(deflayer base a)".write(toFile: service.configurationPath, atomically: true, encoding: .utf8)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service, keymapPreferences: preferences)
        manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil) }
        let coordinator = SaveCoordinator(configurationService: service)
        try await body(service, manager, coordinator)
    }
}
