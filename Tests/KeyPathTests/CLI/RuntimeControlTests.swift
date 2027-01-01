import Darwin
import Foundation
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathWizardCore
@preconcurrency import XCTest

@MainActor
final class RuntimeControlTests: XCTestCase {
    private var directory: URL!
    private var server: RuntimeControlServer!

    override func setUp() async throws {
        // Short path: sockaddr_un holds ~104 bytes.
        directory = URL(fileURLWithPath: "/tmp/kp-rc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        server = RuntimeControlServer()
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private var socketPath: String {
        directory.appendingPathComponent("runtime.sock").path
    }

    private func response(_ operation: RuntimeControl.Operation, state: RuntimeControl.State) -> RuntimeControl.Response {
        .init(ok: true, operation: operation, state: state, workerPID: state == .running ? 42 : nil, failure: nil,
              lastError: nil, layer: "base", appPID: getpid(), appVersion: "test")
    }

    private func send(_ operation: RuntimeControl.Operation) async throws -> RuntimeControl.Response {
        let path = socketPath
        return try await Task.detached { try RuntimeControl.send(.init(operation: operation), timeout: 5, socketPath: path) }.value
    }

    func testRequestsReachTheHandlerAndAnswersComeBack() async throws {
        var seen: [RuntimeControl.Operation] = []
        server.start(directory: directory) { request in
            seen.append(request.operation)
            return self.response(request.operation, state: request.operation == .stop ? .stopped : .running)
        }
        let status = try await send(.status)
        XCTAssertEqual(status.state, .running)
        XCTAssertEqual(status.workerPID, 42)
        let stopped = try await send(.stop)
        XCTAssertEqual(stopped.operation, .stop)
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertEqual(seen, [.status, .stop])
    }

    /// A command that gave up while the app was busy. Answering it ended the app
    /// with SIGPIPE, and carrying it out late would surprise whoever cancelled it.
    func testARequestWhoseSenderHasGoneIsDroppedAndTheAppKeepsServing() async throws {
        var seen: [RuntimeControl.Operation] = []
        server.start(directory: directory) { request in
            seen.append(request.operation)
            return self.response(request.operation, state: .running)
        }
        // This test holds the main actor, so the request waits until the sender is gone.
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try RuntimeControl.makeAddress(socketPath)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connected, 0)
        var request = try JSONEncoder().encode(RuntimeControl.Request(operation: .stop))
        request.append(0x0A)
        try RuntimeControl.writeAll(client, request)
        close(client)

        for _ in 0 ..< 3 {
            let answer = try await send(.status)
            XCTAssertEqual(answer.state, .running)
        }
        XCTAssertEqual(seen, [.status, .status, .status])
    }

    func testSocketIsPrivateToThisUser() {
        server.start(directory: directory) { self.response($0.operation, state: .running) }
        var info = stat()
        XCTAssertEqual(lstat(directory.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(lstat(socketPath, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(info.st_mode & 0o077, 0, "no group or other access")
    }

    func testNoAppMeansAppNotRunning() async {
        do {
            _ = try await send(.status)
            XCTFail("Nothing is listening")
        } catch {
            XCTAssertEqual(error as? RuntimeControl.ClientError, .appNotRunning)
        }
    }

    func testStaleSocketFromACrashIsReplaced() async throws {
        let stale = RuntimeControlServer()
        stale.start(directory: directory) { self.response($0.operation, state: .stopped) }
        // A crash leaves the socket file behind with nobody listening.
        stale.stop()
        server.start(directory: directory) { self.response($0.operation, state: .running) }
        let answer = try await send(.status)
        XCTAssertEqual(answer.state, .running)
    }

    /// Uninstall copies Application Support, and a socket cannot be copied:
    /// the server removes it first, and serves again if the uninstall fails.
    func testWithdrawForUninstallRemovesTheSocketAndRestoreServesAgain() async throws {
        server.start(directory: directory) { self.response($0.operation, state: .running) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
        server.withdrawForUninstall()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        do {
            _ = try await send(.status)
            XCTFail("Nothing should be listening")
        } catch {
            XCTAssertEqual(error as? RuntimeControl.ClientError, .appNotRunning)
        }
        server.restoreAfterFailedUninstall()
        let answer = try await send(.status)
        XCTAssertEqual(answer.state, .running)
    }

    func testHandlerMapsRuntimeStatusToResponseStates() {
        let cases: [(RuntimeStatus, RuntimeControl.State, Int?, String?)] = [
            (.running(pid: 7), .running, 7, nil), (.starting, .starting, nil, nil), (.stopped, .stopped, nil, nil),
            (.failed(reason: "held keys"), .failed, nil, "held keys"), (.unknown, .unknown, nil, nil),
        ]
        for (status, state, pid, failure) in cases {
            let response = RuntimeControlHandler.response(ok: true, operation: .status, status: status, lastError: nil)
            XCTAssertEqual(response.state, state)
            XCTAssertEqual(response.workerPID, pid)
            XCTAssertEqual(response.failure, failure)
            let paused = RuntimeControlHandler.response(ok: true, operation: .status, status: status, lastError: nil, pausedForPassword: true)
            XCTAssertEqual(paused.failure?.contains("password field") ?? false, state != .running)
            if let failure { XCTAssertTrue(paused.failure?.contains(failure) == true, "The pause must not hide a failure") }
            let off = RuntimeControlHandler.response(ok: true, operation: .status, status: status, lastError: nil, turnedOff: true)
            XCTAssertEqual(off.failure?.contains("turned remapping off") ?? false, state == .stopped)
            // A restart with a key held waits, so the command must wait too.
            let waiting = RuntimeControlHandler.response(ok: false, operation: .restart, status: status, lastError: nil, waitingToStart: true)
            XCTAssertEqual(waiting.state, [.stopped, .failed].contains(state) ? .starting : state)
        }
    }
}
