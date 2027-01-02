import Foundation
@testable import KeyPathAppKit
import XCTest

@MainActor
final class ScriptApprovalLifecycleTests: XCTestCase {
    func testDisablingScriptsRevokesPendingConfirmation() async throws {
        try await withFixture { dispatcher, security, path, executed in
            var confirm: (() -> Void)?
            var errors: [String] = []
            dispatcher.onScriptConfirmationNeeded = { confirm = $0.runOnce }
            dispatcher.onError = { errors.append($0) }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            let approve = try XCTUnwrap(confirm)
            security.isScriptExecutionEnabled = false
            approve()
            await dispatcher.scriptTask?.value
            XCTAssertTrue(executed.paths.isEmpty)
            XCTAssertTrue(errors.contains(where: { $0.contains("disabled") }))
        }
    }

    func testForgetWhileDisabledRequiresFreshConsent() async throws {
        try await withFixture { dispatcher, security, path, executed in
            let action = try XCTUnwrap(KeyPathActionURI(string: "script:" + path))
            var always: (() -> Void)?
            dispatcher.onScriptConfirmationNeeded = { always = $0.alwaysAllow }
            _ = dispatcher.dispatch(action)
            try XCTUnwrap(always)()
            await dispatcher.scriptTask?.value
            XCTAssertEqual(security.approvedScripts?.map(\.path), [path])
            security.isScriptExecutionEnabled = false
            XCTAssertTrue(security.forgetApprovedScripts())
            XCTAssertFalse(security.isScriptExecutionEnabled)
            XCTAssertEqual(security.approvedScripts, [])
            security.isScriptExecutionEnabled = true
            var prompted = false
            dispatcher.onScriptConfirmationNeeded = {
                prompted = true
                $0.cancel()
            }
            _ = dispatcher.dispatch(action)
            await dispatcher.scriptTask?.value
            XCTAssertTrue(prompted)
            XCTAssertEqual(executed.paths, [path])
        }
    }

    func testRemovingOneApprovalMakesOnlyThatScriptAskAgain() async throws {
        try await withFixture { _, security, path, _ in
            let other = path + ".other.sh"
            try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: other))
            defer { try? FileManager.default.removeItem(atPath: other) }
            for script in [path, other] {
                guard case let .needsConfirmation(asked, digest) = security.checkExecution(at: script) else { return XCTFail(script) }
                XCTAssertTrue(security.alwaysAllow(path: asked, digest: digest))
            }
            XCTAssertTrue(security.forgetApprovedScript(at: path))
            guard case .needsConfirmation = security.checkExecution(at: path) else { return XCTFail("It must ask again") }
            guard case .allowed = security.checkExecution(at: other) else { return XCTFail("The other one stays allowed") }

            try Data("#!/bin/sh\necho edited\n".utf8).write(to: URL(fileURLWithPath: other))
            security.refreshApprovedScripts()
            XCTAssertEqual(security.approvedScripts, [.init(path: other, status: .changed)])
            try FileManager.default.removeItem(atPath: other)
            security.refreshApprovedScripts()
            XCTAssertEqual(security.approvedScripts, [.init(path: other, status: .missing)])
        }
    }

    func testDeletedScriptCannotUsePendingConfirmation() async throws {
        try await withFixture { dispatcher, _, path, executed in
            var confirm: (() -> Void)?
            dispatcher.onScriptConfirmationNeeded = { confirm = $0.runOnce }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            try FileManager.default.removeItem(atPath: path)
            try XCTUnwrap(confirm)()
            await dispatcher.scriptTask?.value
            XCTAssertTrue(executed.paths.isEmpty)
        }
    }

    func testApprovedScriptExecutesOnceWithoutAnotherDialog() async throws {
        try await withFixture { dispatcher, _, path, executed in
            var confirm: (() -> Void)?
            var prompts = 0
            dispatcher.onScriptConfirmationNeeded = { prompts += 1; confirm = $0.runOnce }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            try XCTUnwrap(confirm)()
            await dispatcher.scriptTask?.value
            XCTAssertEqual(prompts, 1)
            XCTAssertEqual(executed.paths, [path])
        }
    }

    func testCancelledScriptDoesNotExecute() async throws {
        try await withFixture { dispatcher, _, path, executed in
            dispatcher.onScriptConfirmationNeeded = { $0.cancel() }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            await dispatcher.scriptTask?.value
            XCTAssertTrue(executed.paths.isEmpty)
        }
    }

    func testMissingConfirmationHandlerReportsFailure() async throws {
        try await withFixture { dispatcher, _, path, executed in
            let result = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            if case .failed = result {} else { XCTFail("No approval UI cannot be reported as success") }
            XCTAssertTrue(executed.paths.isEmpty)
        }
    }

    func testScriptEditedAfterPromptDoesNotRun() async throws {
        try await withFixture { dispatcher, _, path, executed in
            var confirm: (() -> Void)?
            var errors: [String] = []
            dispatcher.onScriptConfirmationNeeded = { confirm = $0.runOnce }
            dispatcher.onError = { errors.append($0) }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            try Data("#!/bin/sh\necho swapped\n".utf8).write(to: URL(fileURLWithPath: path))
            try XCTUnwrap(confirm)()
            await dispatcher.scriptTask?.value
            XCTAssertTrue(executed.paths.isEmpty)
            XCTAssertTrue(errors.contains(where: { $0.contains("changed") }))
        }
    }

    func testAlwaysAllowRunsLaterWithoutAsking() async throws {
        try await withFixture { dispatcher, _, path, executed in
            var always: (() -> Void)?
            var prompts = 0
            dispatcher.onScriptConfirmationNeeded = { prompts += 1; always = $0.alwaysAllow }
            let uri = try XCTUnwrap(KeyPathActionURI(string: "script:" + path))
            _ = dispatcher.dispatch(uri)
            try XCTUnwrap(always)()
            await dispatcher.scriptTask?.value
            _ = dispatcher.dispatch(uri)
            await dispatcher.scriptTask?.value
            XCTAssertEqual(prompts, 1)
            XCTAssertEqual(executed.paths, [path, path])
        }
    }

    func testAlwaysAllowRefusesScriptChangedWhileAsking() async throws {
        try await withFixture { dispatcher, security, path, executed in
            var always: (() -> Void)?
            var errors: [String] = []
            dispatcher.onScriptConfirmationNeeded = { always = $0.alwaysAllow }
            dispatcher.onError = { errors.append($0) }
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + path)))
            try Data("#!/bin/sh\necho swapped\n".utf8).write(to: URL(fileURLWithPath: path))
            try XCTUnwrap(always)()
            await dispatcher.scriptTask?.value
            XCTAssertTrue(executed.paths.isEmpty)
            security.refreshApprovedScripts()
            XCTAssertEqual(security.approvedScripts, [], "Nothing is remembered for changed contents")
            XCTAssertTrue(errors.contains(where: { $0.contains("changed") }))
        }
    }

    private final class Executed { var paths: [String] = [] }

    private func withFixture(_ body: (ActionDispatcher, ScriptSecurityService, String, Executed) async throws -> Void) async throws {
        let suite = "ScriptApprovalLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("approval-\(UUID().uuidString).sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        defer { try? FileManager.default.removeItem(at: script) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        security.isScriptExecutionEnabled = true
        let executed = Executed()
        let keyboard = LiveKeyboardOverlayController(defaults: defaults)
        let dispatcher = ActionDispatcher(scriptSecurityService: security, scriptExecutor: { executed.paths.append($0) }, launcherKeyboard: { keyboard })
        try await body(dispatcher, security, script.path, executed)
    }
}
