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

        let gate = Gate()
        var finished: [String: Bool] = [:]
        let dispatcher = ActionDispatcher(scriptSecurityService: security, scriptExecutor: { path in
            if path == scripts[0] { await gate.wait() }
            finished[path] = !Task.isCancelled
        })
        dispatcher.onScriptConfirmationNeeded = { $0.runOnce() }

        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + scripts[0])))
        let first = try XCTUnwrap(dispatcher.scriptTask)
        await gate.untilWaiting()
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "script:" + scripts[1])))
        await dispatcher.scriptTask?.value
        XCTAssertEqual(finished, [scripts[1]: true], "The second does not wait for the first")
        gate.open()
        await first.value
        XCTAssertEqual(finished[scripts[0]], true, "The second cut off the first")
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
        await gate.untilWaiting()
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

    func testAnEngineThatDoesNotAnswerIsReported() async throws {
        let dispatcher = ActionDispatcher(virtualKeySender: { _, _ in nil })
        var errors: [String] = []
        dispatcher.onError = { errors.append($0) }
        _ = try dispatcher.dispatch(XCTUnwrap(KeyPathActionURI(string: "keypath://fakekey/nav/tap")))
        await dispatcher.fakeKeyTask?.value
        XCTAssertEqual(errors.count, 1)
    }

    @MainActor
    private final class Gate {
        private var held: CheckedContinuation<Void, Never>?
        private var arrival: CheckedContinuation<Void, Never>?

        func wait() async {
            await withCheckedContinuation {
                held = $0
                arrival?.resume()
                arrival = nil
            }
        }

        func untilWaiting() async {
            guard held == nil else { return }
            await withCheckedContinuation { arrival = $0 }
        }

        func open() {
            held?.resume()
            held = nil
        }
    }
}
