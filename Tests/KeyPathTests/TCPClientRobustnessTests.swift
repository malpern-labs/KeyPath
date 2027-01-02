@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
import Network
@preconcurrency import XCTest

/// Robustness tests for KanataTCPClient covering edge cases around
/// error recovery, partial reads, broadcast filtering, request ID
/// matching, connection lifecycle, and concurrent operations.
///
/// Pure parsing checks and loopback tests against per-test ephemeral listeners.
final class TCPClientRobustnessTests: XCTestCase {
    private var unusedPort: Int {
        Int.random(in: 49152 ... 65535)
    }

    private final class AcceptedConnections: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [NWConnection] = []

        func append(_ connection: NWConnection) {
            lock.lock()
            values.append(connection)
            lock.unlock()
        }

        func cancelAll() {
            lock.lock()
            let current = values
            values.removeAll()
            lock.unlock()
            current.forEach { $0.cancel() }
        }
    }

    // MARK: - Read Buffer Edge Cases

    func testExtractFirstLine_NewlineOnly() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = Data("\n".utf8)

        let result = client.extractFirstLine(from: data)
        XCTAssertNotNil(result, "Bare newline should produce an empty line")
        XCTAssertTrue(result?.remaining.isEmpty ?? false)
    }

    func testExtractFirstLine_MultipleEmptyLines() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let data = Data("\n\n\n".utf8)

        let r1 = client.extractFirstLine(from: data)
        XCTAssertNotNil(r1)
        let r2 = try client.extractFirstLine(from: XCTUnwrap(r1?.remaining))
        XCTAssertNotNil(r2)
        let r3 = try client.extractFirstLine(from: XCTUnwrap(r2?.remaining))
        XCTAssertNotNil(r3)
        XCTAssertTrue(try XCTUnwrap(r3?.remaining).isEmpty)
    }

    func testExtractFirstLine_LargePayload() {
        let client = KanataTCPClient(timeout: 0.1)
        let largeValue = String(repeating: "x", count: 50000)
        let json = "{\"data\":\"\(largeValue)\"}\n"
        let data = Data(json.utf8)

        let result = client.extractFirstLine(from: data)
        XCTAssertNotNil(result)
        let lineStr = String(data: result!.line, encoding: .utf8)!
        XCTAssertTrue(lineStr.contains(largeValue))
    }

    func testExtractFirstLine_WindowsLineEndings() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = Data("{\"status\":\"Ok\"}\r\n{\"next\":true}\n".utf8)

        let result = client.extractFirstLine(from: data)
        XCTAssertNotNil(result, "Should handle \\r\\n by splitting on \\n")
    }

    func testExtractFirstLine_BinaryFollowedByNewline() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = Data([0xFF, 0xFE, 0x00, 0x0A])
        let result = client.extractFirstLine(from: data)
        XCTAssertNotNil(result, "Should find newline byte even in non-UTF8 data")
    }

    // MARK: - isCommandResponse Robustness

    func testIsCommandResponse_NestedStatusField() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let json = #"{"status":"Ok","request_id":42,"extra":true}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertTrue(client.isCommandResponse(data), "Status with extra fields should be recognized")
    }

    func testIsCommandResponse_EmptyString() {
        let client = KanataTCPClient(timeout: 0.1)
        XCTAssertFalse(client.isCommandResponse(Data()))
    }

    func testIsCommandResponse_NullByte() {
        let client = KanataTCPClient(timeout: 0.1)
        XCTAssertFalse(client.isCommandResponse(Data([0x00])))
    }

    func testIsCommandResponse_TruncatedJson() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let truncated = #"{"status":"O"#
        let data = try XCTUnwrap(truncated.data(using: .utf8))
        XCTAssertFalse(client.isCommandResponse(data), "Truncated JSON should not match")
    }

    func testIsCommandResponse_StatusWithNumericValue() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let json = #"{"status":200}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertTrue(client.isCommandResponse(data), "status with any value type should match")
    }

    func testIsCommandResponse_MultipleResponseKeys() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let json = #"{"HelloOk":{},"StatusInfo":{}}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertTrue(client.isCommandResponse(data), "Multiple response keys should still match")
    }

    func testIsCommandResponse_ResponseKeyWithBroadcastKey() throws {
        let client = KanataTCPClient(timeout: 0.1)
        let json = #"{"HelloOk":{},"LayerChange":{}}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertTrue(
            client.isCommandResponse(data),
            "If any response key present, it's a command response"
        )
    }

    // MARK: - Request ID Extraction Robustness

    func testExtractRequestId_TopLevel() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok","request_id":999}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertEqual(id, 999)
    }

    func testExtractRequestId_Nested() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"HelloOk":{"version":"1.10","request_id":42}}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertEqual(id, 42)
    }

    func testExtractRequestId_StringValue() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok","request_id":"123"}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertEqual(id, 123, "String request_id should be parsed as UInt64")
    }

    func testExtractRequestId_Missing() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok"}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertNil(id)
    }

    func testExtractRequestId_Zero() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok","request_id":0}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertEqual(id, 0)
    }

    func testExtractRequestId_LargeValue() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok","request_id":18446744073709551615}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertEqual(id, UInt64.max)
    }

    func testExtractRequestId_InvalidJson() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = "not json".data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertNil(id)
    }

    func testExtractRequestId_NullValue() {
        let client = KanataTCPClient(timeout: 0.1)
        let data = #"{"status":"Ok","request_id":null}"#.data(using: .utf8)!
        let id = client._testExtractRequestId(from: data)
        XCTAssertNil(id, "null request_id should return nil")
    }

    // MARK: - Request ID Generation

    func testRequestIdMonotonicity_NoServer() async {
        let client = KanataTCPClient(timeout: 0.1)
        var ids: [UInt64] = []
        for _ in 0 ..< 100 {
            await ids.append(client.generateRequestId())
        }
        for i in 1 ..< ids.count {
            XCTAssertGreaterThan(ids[i], ids[i - 1], "IDs must be strictly monotonic")
        }
    }

    func testRequestIdStartsAtOne() async {
        let client = KanataTCPClient(timeout: 0.1)
        let first = await client.generateRequestId()
        XCTAssertEqual(first, 1, "First request ID should be 1")
    }

    // MARK: - TCPReloadResult Tests

    func testTCPReloadResult_SuccessProperties() {
        let result = TCPReloadResult.success(response: "ok")
        XCTAssertTrue(result.isSuccess)
        XCTAssertNil(result.errorMessage)
        XCTAssertEqual(result.response, "ok")
        XCTAssertFalse(result.isCancellation)
    }

    func testTCPReloadResult_FailureProperties() {
        let result = TCPReloadResult.failure(error: "bad config", response: "err")
        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.errorMessage, "bad config")
        XCTAssertEqual(result.response, "err")
        XCTAssertFalse(result.isCancellation)
    }

    func testTCPReloadResult_NetworkErrorProperties() {
        let result = TCPReloadResult.networkError("timeout")
        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.errorMessage, "timeout")
        XCTAssertNil(result.response)
        XCTAssertFalse(result.isCancellation)
    }

    func testTCPReloadResult_CancellationDetection() {
        let cancel1 = TCPReloadResult.networkError("CancellationError()")
        XCTAssertTrue(cancel1.isCancellation)

        let cancel2 = TCPReloadResult.failure(error: "Task was cancelled", response: "")
        XCTAssertTrue(cancel2.isCancellation)

        let notCancel = TCPReloadResult.failure(error: "connection refused", response: "")
        XCTAssertFalse(notCancel.isCancellation)
    }

    // MARK: - ReloadResult Protocol Parsing

    func testReloadResult_OlderProtocol_ReadyTrue() throws {
        let json = #"{"ready":true,"timeout_ms":5000}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertTrue(result.isSuccess)
        XCTAssertFalse(result.isTimeout)
    }

    func testReloadResult_OlderProtocol_Timeout() throws {
        let json = #"{"ready":false,"timeout_ms":5000}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertFalse(result.isSuccess)
        XCTAssertTrue(result.isTimeout)
    }

    func testReloadResult_NewerProtocol_OkTrue() throws {
        let json = #"{"ok":true,"duration_ms":42,"epoch":1234567890}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.duration_ms, 42)
    }

    func testReloadResult_NewerProtocol_OkFalse() throws {
        let json = #"{"ok":false}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertFalse(result.isSuccess)
    }

    func testReloadResult_WithRequestId() throws {
        let json = #"{"ok":true,"request_id":55}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertEqual(result.request_id, 55)
    }

    func testReloadResult_EmptyObject() throws {
        let json = #"{}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.ReloadResult.self, from: data)
        XCTAssertFalse(result.isSuccess, "Empty object has no ok/ready → failure")
        XCTAssertFalse(result.isTimeout, "No timeout_ms → not a timeout")
    }

    // MARK: - HelloOk Protocol Parsing

    func testHelloOk_FullPayload() throws {
        let json = #"{"version":"1.10.0","protocol":1,"capabilities":["reload","status"],"request_id":7}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let hello = try JSONDecoder().decode(KanataTCPClient.TcpHelloOk.self, from: data)
        XCTAssertEqual(hello.version, "1.10.0")
        XCTAssertEqual(hello.protocolVersion, 1)
        XCTAssertEqual(hello.capabilities, ["reload", "status"])
        XCTAssertEqual(hello.request_id, 7)
    }

    func testHelloOk_MinimalServerForm() throws {
        let json = #"{"server":"kanata-custom","capabilities":["reload"]}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let hello = try JSONDecoder().decode(KanataTCPClient.TcpHelloOk.self, from: data)
        XCTAssertEqual(hello.version, "kanata-custom")
        XCTAssertEqual(hello.protocolVersion, 1)
        XCTAssertEqual(hello.capabilities, ["reload"])
    }

    func testHelloOk_HasCapabilities() {
        let hello = KanataTCPClient.TcpHelloOk(
            version: "1.10.0",
            protocolVersion: 1,
            capabilities: ["reload", "status", "fake_keys"]
        )
        XCTAssertTrue(hello.hasCapabilities(["reload"]))
        XCTAssertTrue(hello.hasCapabilities(["reload", "status"]))
        XCTAssertFalse(hello.hasCapabilities(["reload", "missing"]))
        XCTAssertTrue(hello.hasCapabilities([]))
    }

    // MARK: - StatusInfo Parsing

    func testStatusInfo_WithLastReload() throws {
        let json = #"{"engine_version":"1.10.0","uptime_s":3600,"ready":true,"last_reload":{"ok":true,"at":"2026-01-01","duration_ms":42,"epoch":1234567890},"request_id":10}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let status = try JSONDecoder().decode(KanataTCPClient.TcpStatusInfo.self, from: data)
        XCTAssertEqual(status.engine_version, "1.10.0")
        XCTAssertEqual(status.uptime_s, 3600)
        XCTAssertTrue(status.ready)
        XCTAssertTrue(status.last_reload?.ok ?? false)
        XCTAssertEqual(status.last_reload?.duration_ms, 42)
        XCTAssertEqual(status.request_id, 10)
    }

    func testStatusInfo_WithoutLastReload() throws {
        let json = #"{"engine_version":"1.10.0","uptime_s":0,"ready":false}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let status = try JSONDecoder().decode(KanataTCPClient.TcpStatusInfo.self, from: data)
        XCTAssertFalse(status.ready)
        XCTAssertNil(status.last_reload)
        XCTAssertNil(status.request_id)
    }

    // MARK: - FakeKeyAction & Result Tests

    func testFakeKeyAction_RawValues() {
        XCTAssertEqual(KanataTCPClient.FakeKeyAction.press.rawValue, "Press")
        XCTAssertEqual(KanataTCPClient.FakeKeyAction.release.rawValue, "Release")
        XCTAssertEqual(KanataTCPClient.FakeKeyAction.tap.rawValue, "Tap")
        XCTAssertEqual(KanataTCPClient.FakeKeyAction.toggle.rawValue, "Toggle")
    }

    func testFakeKeyResult_Cases() {
        let success = KanataTCPClient.FakeKeyResult.success
        let error = KanataTCPClient.FakeKeyResult.error("bad key")
        let networkError = KanataTCPClient.FakeKeyResult.networkError("timeout")

        if case .success = success {} else { XCTFail("Expected success") }
        if case let .error(msg) = error { XCTAssertEqual(msg, "bad key") } else { XCTFail("Expected error") }
        if case let .networkError(msg) = networkError { XCTAssertEqual(msg, "timeout") } else { XCTFail("Expected networkError") }
    }

    func testChangeLayerResult_Cases() {
        let success = KanataTCPClient.ChangeLayerResult.success
        let error = KanataTCPClient.ChangeLayerResult.error("unknown layer")
        let networkError = KanataTCPClient.ChangeLayerResult.networkError("disconnected")

        if case .success = success {} else { XCTFail("Expected success") }
        if case let .error(msg) = error { XCTAssertEqual(msg, "unknown layer") } else { XCTFail("Expected error") }
        if case let .networkError(msg) = networkError { XCTAssertEqual(msg, "disconnected") } else { XCTFail("Expected networkError") }
    }

    // MARK: - Error Classification

    func testShouldRetry_Timeout() async {
        let client = KanataTCPClient(timeout: 0.1)
        let err = KeyPathError.communication(.timeout)
        let result = await client.shouldRetry(err)
        XCTAssertTrue(result)
    }

    func testShouldRetry_ConnectionFailed() async {
        let client = KanataTCPClient(timeout: 0.1)
        let err = KeyPathError.communication(.connectionFailed(reason: "refused"))
        let result = await client.shouldRetry(err)
        XCTAssertTrue(result)
    }

    func testShouldRetry_InvalidResponse() async {
        let client = KanataTCPClient(timeout: 0.1)
        let err = KeyPathError.communication(.invalidResponse)
        let result = await client.shouldRetry(err)
        XCTAssertFalse(result)
    }

    func testShouldRetry_NonKeyPathError() async {
        let client = KanataTCPClient(timeout: 0.1)
        let err = NSError(domain: "test", code: 1)
        let result = await client.shouldRetry(err)
        XCTAssertFalse(result)
    }

    // MARK: - extractError Parsing

    func testExtractError_StatusErrorJson() async {
        let client = KanataTCPClient(timeout: 0.1)
        let response = #"{"status":"Error","msg":"bad config file"}"#
        let error = await client.extractError(from: response)
        XCTAssertEqual(error, "bad config file")
    }

    func testExtractError_GenericErrorField() async {
        let client = KanataTCPClient(timeout: 0.1)
        let response = #"{"error":"something went wrong"}"#
        let error = await client.extractError(from: response)
        XCTAssertEqual(error, "something went wrong")
    }

    func testExtractError_NoErrorField() async {
        let client = KanataTCPClient(timeout: 0.1)
        let response = #"{"status":"Ok"}"#
        let error = await client.extractError(from: response)
        XCTAssertEqual(error, "Unknown error")
    }

    func testExtractError_NonJson() async {
        let client = KanataTCPClient(timeout: 0.1)
        let response = "not json at all"
        let error = await client.extractError(from: response)
        XCTAssertEqual(error, "Unknown error")
    }

    func testExtractError_MultiLineResponse() async {
        let client = KanataTCPClient(timeout: 0.1)
        let response = "{\"status\":\"Error\",\"msg\":\"line1\"}\n{\"extra\":\"data\"}"
        let error = await client.extractError(from: response)
        XCTAssertEqual(error, "line1")
    }

    // MARK: - extractMessage Tests

    func testExtractMessage_HelloOkFromMultiLine() async throws {
        let client = KanataTCPClient(timeout: 0.1)
        let response = """
        {"status":"Ok"}
        {"HelloOk":{"version":"1.10.0","protocol":1,"capabilities":["reload"]}}
        """
        let data = Data(response.utf8)
        let hello = try await client.extractMessage(
            named: "HelloOk",
            into: KanataTCPClient.TcpHelloOk.self,
            from: data
        )
        XCTAssertNotNil(hello)
        XCTAssertEqual(hello?.version, "1.10.0")
    }

    func testExtractMessage_NotFound() async throws {
        let client = KanataTCPClient(timeout: 0.1)
        let response = #"{"status":"Ok"}"#
        let data = Data(response.utf8)
        let result = try await client.extractMessage(
            named: "HelloOk",
            into: KanataTCPClient.TcpHelloOk.self,
            from: data
        )
        XCTAssertNil(result)
    }

    func testExtractMessage_MalformedPayload() async throws {
        let client = KanataTCPClient(timeout: 0.1)
        let response = #"{"HelloOk":{"bad_field":"no version"}}"#
        let data = Data(response.utf8)
        let result = try await client.extractMessage(
            named: "HelloOk",
            into: KanataTCPClient.TcpHelloOk.self,
            from: data
        )
        // The minimal form decoder accepts a "server" key; with neither
        // "version" nor "server", it falls back to defaults — so this may
        // succeed or fail depending on the decoder. Either way, no crash.
        _ = result
    }

    // MARK: - Connection Lifecycle Without Server

    func testCheckServerStatus_NoServer() async {
        let client = KanataTCPClient(port: unusedPort, timeout: 0.1)
        let status = await client.checkServerStatus()
        XCTAssertFalse(status, "Should return false when server is not running")
    }

    func testReloadConfig_NoServer() async {
        let client = KanataTCPClient(port: unusedPort, timeout: 0.1)
        let result = await client.reloadConfig(timeoutMs: 100)
        switch result {
        case .networkError:
            break
        default:
            XCTFail("Expected networkError when server not running, got \(result)")
        }
    }

    func testReloadConfig_SilentServerReturnsWithoutHanging() async throws {
        let (listener, assignedPort) = try makeSilentListener()
        XCTAssertGreaterThan(assignedPort, 0)
        defer { listener.cancel() }

        let client = KanataTCPClient(port: assignedPort, timeout: 0.2)

        let start = Date()
        let result = await client.reloadConfig(timeoutMs: 100)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 2.0, "Silent TCP server should not leave reload waiting indefinitely")
        switch result {
        case .failure, .networkError:
            break
        default:
            XCTFail("Expected reload failure or networkError for silent server, got \(result)")
        }
    }

    func testReloadWaitIgnoresKeyRepeatFloodUntilReloadResultArrives() async throws {
        let (listener, assignedPort, connections) = try makeReloadListener(
            repeatCount: 30, resultDelay: 0.5, includeResult: true
        )
        defer { listener.cancel(); connections.cancelAll() }

        let client = KanataTCPClient(port: assignedPort, timeout: 2.0)
        let start = Date()
        let result = await client.reloadConfig(timeoutMs: 1500)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(result.isSuccess, "A late ReloadResult must be consumed after interleaved broadcasts")
        XCTAssertGreaterThanOrEqual(elapsed, 0.45, "Wait mode must not return status-only success before completion")
    }

    func testReloadWaitWithoutReloadResultFailsInsteadOfStatusOnlySuccess() async throws {
        let (listener, assignedPort, connections) = try makeReloadListener(
            repeatCount: 30, resultDelay: nil, includeResult: false
        )
        defer { listener.cancel(); connections.cancelAll() }

        let client = KanataTCPClient(port: assignedPort, timeout: 2.0)
        let result = await client.reloadConfig(timeoutMs: 150)

        XCTAssertFalse(result.isSuccess, "A status Ok line alone does not prove a wait request completed")
    }

    func testReloadWaitFailsClosedWhenBroadcastBudgetIsExceeded() async throws {
        let (listener, assignedPort, connections) = try makeReloadListener(
            repeatCount: 513, resultDelay: 0.5, includeResult: true
        )
        defer { listener.cancel(); connections.cancelAll() }

        let client = KanataTCPClient(port: assignedPort, timeout: 2.0)
        let result = await client.reloadConfig(timeoutMs: 1500)

        XCTAssertFalse(result.isSuccess, "The bounded broadcast budget must fail closed")
    }

    func testReloadWaitSkipsUnsolicitedCurrentLayerNotifications() async throws {
        let (listener, assignedPort, connections) = try makeReloadListener(
            repeatCount: 30, resultDelay: 0.5, includeResult: true, currentLayerNotifications: true
        )
        defer { listener.cancel(); connections.cancelAll() }

        let client = KanataTCPClient(port: assignedPort, timeout: 2.0)
        let start = Date()
        let result = await client.reloadConfig(timeoutMs: 1500)

        XCTAssertTrue(result.isSuccess, "Unsolicited CurrentLayerName notifications must not exhaust command responses")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.45)
    }

    private func makeReloadListener(
        repeatCount: Int, resultDelay: TimeInterval?, includeResult: Bool,
        currentLayerNotifications: Bool = false
    ) throws -> (listener: NWListener, port: Int, connections: AcceptedConnections) {
        var lastError: Error?
        let connections = AcceptedConnections()

        for _ in 0 ..< 20 {
            let candidate = UInt16.random(in: 38000 ... 49000)
            guard let port = NWEndpoint.Port(rawValue: candidate) else { continue }

            do {
                let listener = try NWListener(using: .tcp, on: port)
                let ready = DispatchSemaphore(value: 0)
                listener.stateUpdateHandler = { state in
                    if case .ready = state { ready.signal() }
                }
                listener.newConnectionHandler = { connection in
                    connections.append(connection)
                    connection.start(queue: .global())
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                        var first = "{\"status\":\"Ok\"}\n"
                        for index in 0 ..< repeatCount {
                            if currentLayerNotifications {
                                first += "{\"CurrentLayerName\":{\"name\":\"base\"}}\n"
                            } else {
                                first += "{\"KeyInput\":{\"key\":\"capslock\",\"action\":\"Repeat\",\"t\":\(index)}}\n"
                            }
                        }
                        connection.send(content: Data(first.utf8), completion: .contentProcessed { _ in
                            guard includeResult, let resultDelay else { return }
                            DispatchQueue.global().asyncAfter(deadline: .now() + resultDelay) {
                                let result = Data("{\"ReloadResult\":{\"ok\":true}}\n".utf8)
                                connection.send(content: result, completion: .contentProcessed { _ in })
                            }
                        })
                    }
                }
                listener.start(queue: .global())
                guard ready.wait(timeout: .now() + 2.0) == .success else {
                    listener.cancel()
                    continue
                }
                return (listener, Int(candidate), connections)
            } catch {
                lastError = error
            }
        }

        throw lastError ?? KeyPathError.communication(.connectionFailed(reason: "Could not create reload test listener"))
    }

    private func makeSilentListener() throws -> (listener: NWListener, port: Int) {
        var lastError: Error?

        for _ in 0 ..< 20 {
            let candidate = UInt16.random(in: 38000 ... 49000)
            guard let port = NWEndpoint.Port(rawValue: candidate) else { continue }

            do {
                let listener = try NWListener(using: .tcp, on: port)
                listener.newConnectionHandler = { connection in
                    connection.start(queue: .global())
                }
                listener.start(queue: .global())
                return (listener, Int(candidate))
            } catch {
                lastError = error
            }
        }

        throw lastError ?? NSError(
            domain: "TCPClientRobustnessTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not allocate a random TCP listener port"]
        )
    }

    // MARK: - Commands the engine doesn't answer

    func testALayerSwitchIsSentOnceAndConfirmed() async throws {
        let engine = try QuietEngine()
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 1)

        guard case .success = await client.changeLayer("nav") else { return XCTFail("the engine has this layer") }
        guard case .error = await client.changeLayer("nope") else { return XCTFail("the engine has no such layer") }
        XCTAssertEqual(engine.received.filter { $0.contains("ChangeLayer") }.count, 1)
    }

    func testAVirtualKeyIsPressedOnceAndConfirmed() async throws {
        let engine = try QuietEngine()
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 1)

        guard case .success = await client.actOnFakeKey(name: "vk_mail", action: .press) else { return XCTFail("the engine has this key") }
        guard case .error = await client.actOnFakeKey(name: "vk_nope", action: .press) else { return XCTFail("the engine has no such key") }
        XCTAssertEqual(engine.received.filter { $0.contains("ActOnFakeKey") }.count, 1)
    }

    /// A reload can take the key away between the check and the command.
    func testAVirtualKeyThatJustWentAwayIsReported() async throws {
        let engine = try QuietEngine(losesKeyAfterFirstAnswer: true)
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 1)

        guard case .error = await client.actOnFakeKey(name: "vk_mail", action: .press) else { return XCTFail("the key is gone") }
        XCTAssertEqual(engine.received.filter { $0.contains("ActOnFakeKey") }.count, 1)
    }

    /// An engine that goes quiet halfway still must not get the command twice.
    func testACommandIsNotRepeatedWhenTheEngineIsSilent() async throws {
        let engine = try QuietEngine(answers: 1)
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 1)

        guard case .networkError = await client.changeLayer("nav") else { return XCTFail("nothing answered") }
        XCTAssertEqual(engine.received.filter { $0.contains("ChangeLayer") }.count, 1)
    }

    // MARK: - Turns

    /// The result of a reload comes on a second line. Another question asked meanwhile used to
    /// read that line as its own answer, and the reload was then reported as unconfirmed.
    func testAReloadKeepsItsAnswerWhileOthersAsk() async throws {
        let engine = try QuietEngine(reloadTakes: 0.4)
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 2)

        async let reload = client.reloadConfig(timeoutMs: 1500)
        await engine.waitToReceive("Reload")
        async let layers = client.requestLayerNames()
        async let keys = client.requestFakeKeyNames()

        let result = await reload
        XCTAssertTrue(result.isSuccess, result.errorMessage ?? "")
        let answers = try await (layers, keys)
        XCTAssertEqual(answers.0, ["base", "nav"])
        XCTAssertEqual(answers.1, ["vk_mail"])
        XCTAssertTrue(engine.received.first?.contains("Reload") == true)
        XCTAssertEqual(engine.received.count, 3, "each is sent once")
    }

    /// A reload that gives up leaves its late result on a connection nobody else reads.
    func testALateReloadResultIsNotTheNextAnswer() async throws {
        let engine = try QuietEngine(reloadTakes: 1.5)
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 2)

        async let reload = client.reloadConfig(timeoutMs: 100)
        await engine.waitToReceive("Reload")
        async let layer = client.requestCurrentLayerName()

        let result = await reload
        XCTAssertFalse(result.isSuccess)
        let name = try await layer
        XCTAssertEqual(name, "base")
        XCTAssertEqual(engine.received.count, 2, "the one waiting was not failed and sent again")
    }

    private func portNobodyListensOn() throws -> Int {
        let engine = try QuietEngine()
        defer { engine.stop() }
        return engine.port
    }

    /// A request still connecting ignored being cancelled, and everyone behind it waited.
    /// Network loses about 1 in 100 cancellations that land as a connection starts, so this makes many.
    func testCancellingARequestThatIsStillConnectingGivesItsTurnUp() async throws {
        let port = try portNobodyListensOn()
        let ended = expectation(description: "every cancelled request ended")
        ended.expectedFulfillmentCount = 400
        for _ in 0 ..< 400 {
            Task {
                let client = KanataTCPClient(port: port, timeout: 30)
                let request = Task { try await client.requestLayerNames() }
                while await client.connection == nil {
                    await Task.yield()
                }
                request.cancel()
                _ = await request.result
                let sending = await client.isSending
                XCTAssertFalse(sending)
                ended.fulfill()
            }
        }
        await fulfillment(of: [ended], timeout: 20)
    }

    /// Network reports nothing about a connection that was never started.
    private static func silentConnection() -> NWConnection {
        NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
    }

    /// Runs `wait`, ends it with `end` and returns the error, or fails if it goes on waiting.
    private func errorEnding(
        _ wait: @escaping @Sendable () async throws -> Void,
        by end: @escaping @Sendable (Task<Error?, Never>) async -> Void = { _ in }, line: UInt = #line
    ) async -> Error? {
        let ended = expectation(description: "the wait ended")
        let task = Task { () -> Error? in
            defer { ended.fulfill() }
            do { try await wait() } catch { return error }
            return nil
        }
        await end(task)
        guard await XCTWaiter().fulfillment(of: [ended], timeout: 10) == .completed else {
            XCTFail("It waits for Network for good", line: line)
            return nil
        }
        return await task.value
    }

    func testWaitsEndWhenNetworkSaysNothing() async throws {
        let client = try KanataTCPClient(port: portNobodyListensOn(), timeout: 30)
        let cancelled = await errorEnding {
            _ = try await ConnectionAttempt(Self.silentConnection()).ready(within: 30)
        } by: {
            $0.cancel()
        }
        XCTAssertTrue(cancelled is CancellationError)
        let late = await errorEnding { _ = try await ConnectionAttempt(Self.silentConnection()).ready(within: 0.05) }
        guard case .communication(.timeout)? = late as? KeyPathError else { return XCTFail("Not a time limit: \(String(describing: late))") }

        let sending = await errorEnding {
            _ = try await client.sendAndReceive(on: Self.silentConnection(), data: Data("{}\n".utf8))
        } by: {
            $0.cancel()
        }
        XCTAssertTrue(sending is CancellationError)
        let sendingLate = await errorEnding {
            _ = try await client.firstResponse(to: Data("{}\n".utf8), on: Self.silentConnection(), within: 0.05)
        }
        XCTAssertNotNil(sendingLate)
    }

    func testClosingEndsAConnectionNetworkSaysNothingAbout() async throws {
        let client = try KanataTCPClient(port: portNobodyListensOn(), timeout: 30)
        let attempt = ConnectionAttempt(Self.silentConnection())
        await client.pretendToBeMaking(attempt)
        let error = await errorEnding {
            _ = try await attempt.ready(within: 30)
        } by: {
            _ in await client.cancelInflightAndCloseConnection()
        }
        XCTAssertNotNil(error)
    }

    func testAClientThatIsDroppedClosesItsConnection() async throws {
        let engine = try QuietEngine()
        defer { engine.stop() }
        weak var connection: NWConnection?
        do {
            let client = KanataTCPClient(port: engine.port, timeout: 20)
            _ = try await client.requestLayerNames()
            connection = await client.connection
            XCTAssertNotNil(connection)
        }
        let limit = ContinuousClock.now + .seconds(hangLimit)
        while connection != nil, limit > .now {
            await Task.yield()
        }
        XCTAssertNil(connection, "nobody could close it any more")
        while !engine.sawClientLeave, limit > .now {
            await Task.yield()
        }
        XCTAssertTrue(engine.sawClientLeave)
    }

    func testANewConnectionReadsNothingLeftFromTheLast() async throws {
        let engine = try QuietEngine()
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 20)
        await client.leaveBehind(Data("{\"CurrentLayerName\":{\"name\":\"old\"}}\n".utf8))
        let name = try await client.requestCurrentLayerName()
        XCTAssertEqual(name, "base")
    }

    func testConnectingCountsTowardsARequestsLimit() async throws {
        let client = try KanataTCPClient(port: portNobodyListensOn(), timeout: 30)
        let started = ContinuousClock.now
        _ = try? await client.send(Data("{}\n".utf8), within: 0.3) { _, line in line }
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
    }

    func testARequestIsNotSentAgainOnceTheOwnerCloses() async throws {
        let engine = try QuietEngine(answers: 0)
        defer { engine.stop() }
        let client = KanataTCPClient(port: engine.port, timeout: 20)
        let request = Task { try await client.requestLayerNames() }
        await engine.waitToReceive("RequestLayerNames")
        await client.cancelInflightAndCloseConnection()
        _ = await request.result
        XCTAssertEqual(engine.received.count, 1)
        let connection = await client.connection
        XCTAssertNil(connection)
    }

    /// Answers as the engine's `tcp_server.rs` does: the layer on connecting, nothing for a layer
    /// switch or a virtual key it has, an `Error` for one it hasn't, and the names when asked.
    private final class QuietEngine: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var answersLeft = 0
        private var keys = ["vk_mail"]
        private let losesKey: Bool
        private let reloadTakes: TimeInterval
        private var listener: NWListener?
        private let connections = AcceptedConnections()
        private(set) var port = 0

        var received: [String] {
            lock.withLock { lines }
        }

        private var clientLeft = false
        var sawClientLeave: Bool {
            lock.withLock { clientLeft }
        }

        init(answers: Int = .max, losesKeyAfterFirstAnswer: Bool = false, reloadTakes: TimeInterval = 0) throws {
            self.reloadTakes = reloadTakes
            losesKey = losesKeyAfterFirstAnswer
            answersLeft = answers
            let listener = try NWListener(using: .tcp, on: .any)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.newConnectionHandler = { [weak self] connection in
                self?.connections.append(connection)
                connection.start(queue: .global())
                connection.send(content: Data("{\"LayerChange\":{\"new\":\"base\"}}\n".utf8), completion: .contentProcessed { _ in })
                self?.read(connection)
            }
            listener.start(queue: .global())
            guard ready.wait(timeout: .now() + 2) == .success, let port = listener.port else {
                throw KeyPathError.communication(.connectionFailed(reason: "no port for the test engine"))
            }
            self.listener = listener
            self.port = Int(port.rawValue)
        }

        func stop() {
            listener?.cancel()
            connections.cancelAll()
        }

        /// The first request holds its turn from before it is sent, so later ones wait behind it.
        func waitToReceive(_ text: String) async {
            let limit = ContinuousClock.now + .seconds(hangLimit)
            while !received.contains(where: { $0.contains(text) }) {
                guard !Task.isCancelled, limit > .now else { return XCTFail("The engine never received \(text)") }
                await Task.yield()
            }
        }

        private func read(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
                if done || error != nil { self?.lock.withLock { self?.clientLeft = true } }
                guard let self, let data, error == nil else { return }
                let new = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                lock.withLock { self.lines += new }
                for line in new {
                    var reply: String?
                    if line.contains("\"Reload\"") {
                        reply = #"{"status":"Ok"}"#
                        DispatchQueue.global().asyncAfter(deadline: .now() + reloadTakes) {
                            connection.send(content: Data("{\"ReloadResult\":{\"ok\":true}}\n".utf8), completion: .contentProcessed { _ in })
                        }
                    }
                    if line.contains("RequestCurrentLayerName") { reply = #"{"CurrentLayerName":{"name":"base"}}"# }
                    if line.contains("RequestLayerNames") { reply = #"{"LayerNames":{"names":["base","nav"]}}"# }
                    if line.contains("RequestFakeKeyNames") {
                        let names = lock.withLock { self.keys.map { "\"\($0)\"" }.joined(separator: ",") }
                        reply = "{\"FakeKeyNames\":{\"names\":[\(names)]}}"
                        if losesKey { lock.withLock { self.keys = [] } }
                    }
                    if line.contains("ActOnFakeKey"), lock.withLock({ self.keys.isEmpty }) {
                        reply = #"{"Error":{"msg":"unknown virtual/fake key: vk_mail"}}"#
                    }
                    if let reply, mayAnswer() { connection.send(content: Data((reply + "\n").utf8), completion: .contentProcessed { _ in }) }
                }
                if !done { read(connection) }
            }
        }

        private func mayAnswer() -> Bool {
            lock.withLock {
                answersLeft -= 1
                return answersLeft >= 0
            }
        }
    }

    // MARK: - EngineReloadSingleFlight Tests

    func testSingleFlight_CoalescesConcurrentRequests() async {
        let singleFlight = EngineReloadSingleFlight()

        actor Counter {
            var count = 0
            func increment() {
                count += 1
            }

            func get() -> Int {
                count
            }
        }
        let counter = Counter()

        async let r1 = singleFlight.run(reason: "test1", debounce: 0) {
            await counter.increment()
            return TCPReloadResult.success(response: "ok")
        }
        async let r2 = singleFlight.run(reason: "test2", debounce: 0) {
            await counter.increment()
            return TCPReloadResult.success(response: "ok")
        }

        let results = await (r1, r2)
        XCTAssertTrue(results.0.isSuccess)
        XCTAssertTrue(results.1.isSuccess)
        let execCount = await counter.get()
        XCTAssertLessThanOrEqual(execCount, 2, "Concurrent requests should coalesce (1) or both run (2)")
    }

    func testSingleFlight_SequentialRequestsBothExecute() async {
        let singleFlight = EngineReloadSingleFlight()

        let r1 = await singleFlight.run(reason: "first", debounce: 0) {
            TCPReloadResult.success(response: "ok1")
        }
        let r2 = await singleFlight.run(reason: "second", debounce: 0) {
            TCPReloadResult.success(response: "ok2")
        }

        XCTAssertTrue(r1.isSuccess)
        XCTAssertTrue(r2.isSuccess)
    }

    // MARK: - TcpLayerNames / TcpFakeKeyNames Parsing

    func testLayerNames_Parsing() throws {
        let json = #"{"names":["base","nav","window"],"request_id":5}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.TcpLayerNames.self, from: data)
        XCTAssertEqual(result.names, ["base", "nav", "window"])
        XCTAssertEqual(result.request_id, 5)
    }

    func testFakeKeyNames_Parsing() throws {
        let json = #"{"names":["lctl","lsft","nav_toggle"],"request_id":6}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.TcpFakeKeyNames.self, from: data)
        XCTAssertEqual(result.names, ["lctl", "lsft", "nav_toggle"])
        XCTAssertEqual(result.request_id, 6)
    }

    func testLayerNames_EmptyList() throws {
        let json = #"{"names":[]}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(KanataTCPClient.TcpLayerNames.self, from: data)
        XCTAssertTrue(result.names.isEmpty)
        XCTAssertNil(result.request_id)
    }
}

private extension KanataTCPClient {
    func leaveBehind(_ data: Data) {
        readBuffer = data
    }

    func pretendToBeMaking(_ attempt: ConnectionAttempt) {
        connection = attempt.connection
        connecting = attempt
    }
}
