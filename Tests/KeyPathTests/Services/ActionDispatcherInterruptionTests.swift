import Foundation
@testable import KeyPathAppKit
import XCTest

/// Starting an action must not cut off one that is still running.
@MainActor
final class ActionDispatcherInterruptionTests: XCTestCase {
    func testASecondScriptRunsBesideTheFirst() async throws {
        let suite = "ActionDispatcherInterruptionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        security.isScriptExecutionEnabled = true
        let scripts = try (0 ..< 2).map { _ in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("beside-\(UUID().uuidString).sh")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            return url.path
        }
        defer { scripts.forEach { try? FileManager.default.removeItem(atPath: $0) } }

        let keyboard = LiveKeyboardOverlayController(defaults: defaults)
        let gate = Gate()
        var finished: [String: Bool] = [:]
        let dispatcher = ActionDispatcher(scriptSecurityService: security, scriptExecutor: { path in
            if path == scripts[0] { await gate.wait() }
            finished[path] = !Task.isCancelled
        }, launcherKeyboard: { keyboard })
        dispatcher.onScriptConfirmationNeeded = { $0.runOnce() }

        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + scripts[0])))
        let first = try XCTUnwrap(dispatcher.scriptTask)
        await fulfillment(of: [gate.reached], timeout: hangLimit)
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + scripts[1])))
        await dispatcher.scriptTask?.value
        XCTAssertEqual(finished, [scripts[1]: true], "The second does not wait for the first")
        gate.open()
        await first.value
        XCTAssertEqual(finished[scripts[0]], true, "The second cut off the first")
    }

    /// An AppleScript ran on the main thread, so nothing else in KeyPath moved until it ended.
    func testAnAppleScriptDoesNotHoldUpKeyPath() async throws {
        let suite = "ActionDispatcherInterruptionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        security.isScriptExecutionEnabled = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("applescript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let slow = folder.appendingPathComponent("slow.applescript")
        // Runs until this test deletes its folder. AppleScript's own `delay` fails without a login session, as in CI.
        try Data("do shell script \"while [ -d '\(folder.path)' ]; do sleep 0.1; done\"\n".utf8).write(to: slow)
        let failing = folder.appendingPathComponent("failing.applescript")
        try Data("error \"Nope\" number 42\n".utf8).write(to: failing)

        let keyboard = LiveKeyboardOverlayController(defaults: defaults)
        let dispatcher = ActionDispatcher(scriptSecurityService: security, launcherKeyboard: { keyboard })
        dispatcher.onScriptConfirmationNeeded = { $0.runOnce() }
        var errors: [String] = []
        dispatcher.onError = { errors.append($0) }

        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + slow.path)))
        let first = try XCTUnwrap(dispatcher.scriptTask)
        var slowEnded = false
        let watcher = Task { await first.value; slowEnded = true }
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + failing.path)))
        await dispatcher.scriptTask?.value
        XCTAssertFalse(slowEnded, "The second script waited for the first")
        XCTAssertEqual(errors.count, 1, "\(errors)")
        XCTAssertTrue(errors.first?.hasSuffix(": Nope") ?? false, errors.first ?? "")
        first.cancel()
        await watcher.value
    }

    /// A release that overtakes or cancels its press leaves the key down.
    func testVirtualKeysAreAllSentInOrder() async throws {
        let gate = Gate()
        var sent: [String] = []
        var cancelled = false
        let dispatcher = ActionDispatcher(virtualKeySender: { name, action in
            if sent.isEmpty, action == .press { await gate.wait() }
            cancelled = cancelled || Task.isCancelled
            sent.append("\(name) \(action.rawValue)")
            return .success
        })

        var tasks: [Task<Void, Never>] = []
        for action in ["press", "release", "tap"] {
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "keypath://fakekey/nav/\(action)")))
            try tasks.append(XCTUnwrap(dispatcher.fakeKeyTask))
        }
        await fulfillment(of: [gate.reached], timeout: hangLimit)
        // Time for a later key to overtake, if nothing holds it back.
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        gate.open()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(sent, ["nav Press", "nav Release", "nav Tap"])
        XCTAssertFalse(cancelled, "A later key cancelled an earlier one")
    }

    /// The release was refused while KeyPath asked about the press, so allowing the press left the key down.
    func testAReleaseWaitsForTheAnswerAboutItsPress() async throws {
        let suite = "ActionDispatcherInterruptionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for answer in ["allow", "always", "deny"] {
            var sent: [String] = []
            var asked: [ExternalActionConfirmation] = []
            let dispatcher = ActionDispatcher(
                virtualKeySender: { name, action in
                    sent.append("\(name) \(action.rawValue)")
                    return .success
                },
                linkGrants: InMemoryLinkGrantStore()
            )
            // As the real prompts do: one question at a time, and the next is refused.
            dispatcher.onExternalActionConfirmationNeeded = { asked.isEmpty ? asked.append($0) : $0.deny() }
            for link in ["nav/press", "other/release", "nav/release"] {
                _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "keypath://fakekey/\(link)")), origin: .externalURL)
            }
            XCTAssertEqual(sent, [], "Nothing is pressed before the answer")
            let question = try XCTUnwrap(asked.first)
            switch answer {
            case "allow": question.allow()
            case "always": question.alwaysAllow?()
            default: question.deny()
            }
            await dispatcher.fakeKeyTask?.value
            XCTAssertEqual(sent, answer == "deny" ? [] : ["nav Press", "nav Release"], answer)
        }
    }

    func testAnEngineThatDoesNotAnswerIsReported() async throws {
        let dispatcher = ActionDispatcher(virtualKeySender: { _, _ in nil })
        var errors: [String] = []
        dispatcher.onError = { errors.append($0) }
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "keypath://fakekey/nav/tap")))
        await dispatcher.fakeKeyTask?.value
        XCTAssertEqual(errors.count, 1)
    }

    /// Keys held up by an engine that hangs must not all fire once it is back.
    func testAKeyThatWaitedTooLongIsDroppedButAReleaseIsSent() async throws {
        let gate = Gate()
        var sent: [String] = []
        var errors = 0
        let dispatcher = ActionDispatcher(virtualKeySender: { _, action in
            if action == .press { await gate.wait() }
            sent.append(action.rawValue)
            return .success
        }, virtualKeyPatience: .zero)
        dispatcher.onError = { _ in errors += 1 }

        var tasks: [Task<Void, Never>] = []
        for action in ["press", "tap", "release"] {
            _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "keypath://fakekey/nav/\(action)")))
            try tasks.append(XCTUnwrap(dispatcher.fakeKeyTask))
        }
        await fulfillment(of: [gate.reached], timeout: hangLimit)
        gate.open()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(sent, ["Press", "Release"])
        XCTAssertEqual(errors, 1, "The dropped key is reported")
    }

    @MainActor
    private final class Gate {
        let reached = XCTestExpectation(description: "The held work started")
        private var held: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func wait() async {
            reached.fulfill()
            guard !isOpen else { return }
            await withCheckedContinuation { held = $0 }
        }

        func open() {
            isOpen = true
            held?.resume()
            held = nil
        }
    }
}
