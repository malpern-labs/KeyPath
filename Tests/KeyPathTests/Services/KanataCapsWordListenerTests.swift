import Foundation
@testable import KeyPathAppKit
import Network
import os
@preconcurrency import XCTest

final class KanataCapsWordListenerTests: XCTestCase {
    func testReconnectRequestsCurrentStateAfterSubscribing() async throws {
        try await exercise(
            capabilities: ["subscribe", "caps_word_changed", "request_caps_word"],
            subscribesToCapsWord: true,
            requestsCapsWord: true,
            expectedStates: [true, false, true, false],
            reconnect: true
        )
    }

    func testLateSnapshotDoesNotOverwriteALiveChange() async throws {
        try await exercise(
            capabilities: ["subscribe", "caps-word-changed", "request-caps-word"],
            subscribesToCapsWord: true,
            requestsCapsWord: true,
            expectedStates: [false],
            changeBeforeReply: true
        )
    }

    func testTransitionOnlyEngineIsSubscribedWithoutAnUnknownRequest() async throws {
        try await exercise(
            capabilities: ["subscribe", "caps-word-changed"],
            subscribesToCapsWord: true,
            requestsCapsWord: false,
            expectedStates: [true, false]
        )
    }

    func testOlderEngineKeepsItsOrdinarySubscription() async throws {
        try await exercise(
            capabilities: ["subscribe"],
            subscribesToCapsWord: false,
            requestsCapsWord: false,
            expectedStates: []
        )
    }

    private func exercise(
        capabilities: [String],
        subscribesToCapsWord: Bool,
        requestsCapsWord: Bool,
        expectedStates: [Bool],
        reconnect: Bool = false,
        changeBeforeReply: Bool = false
    ) async throws {
        let server = try CapsWordTestEngine(
            capabilities: capabilities, reconnect: reconnect, changeBeforeReply: changeBeforeReply
        )
        defer { server.stop() }
        let ready = expectation(description: "test engine bound to loopback")
        server.start(ready: ready)
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(server.port)

        let synchronized = expectation(description: "listener processed the server's final message")
        let states = OSAllocatedUnfairLock(initialState: [Bool]())
        let listener = KanataEventListener()
        await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: port),
            onLayerChange: { if $0 == "done" { synchronized.fulfill() } },
            onCapsWordChanged: { active in states.withLock { $0.append(active) } }
        )
        // Reconnect includes a second network handshake and a retry delay on a loaded runner.
        await fulfillment(of: [synchronized], timeout: reconnect ? 20 : 6)
        XCTAssertEqual(states.withLock { $0 }, expectedStates)
        await listener.stop()

        let events = [
            "LayerChange", "MessagePush", "ConfigFileReload",
            "HoldActivated", "TapActivated", "KeyInput", "ChordResolved", "TapDanceResolved",
        ] + (subscribesToCapsWord ? ["CapsWordChanged"] : [])
        let expected = ["Subscribe:\(events.joined(separator: ","))"]
            + (requestsCapsWord ? ["RequestCapsWord"] : [])
        XCTAssertEqual(server.handshakes, reconnect ? [expected, expected] : [expected])
    }
}

private final class CapsWordTestEngine: Sendable {
    private struct State: Sendable {
        var connections: [NWConnection] = []
        var handshakes: [[String]] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "CapsWordTestEngine.\(UUID())")
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let hello: Data
    private let reconnect: Bool
    private let sendsCapsWordEvents: Bool
    private let changeBeforeReply: Bool
    private let supportsRequest: Bool

    init(capabilities: [String], reconnect: Bool, changeBeforeReply: Bool) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        hello = try JSONSerialization.data(withJSONObject: ["HelloOk": ["capabilities": capabilities]]) + Data([10])
        self.reconnect = reconnect
        sendsCapsWordEvents = capabilities.contains("caps-word-changed") || reconnect
        self.changeBeforeReply = changeBeforeReply
        supportsRequest = capabilities.contains("request-caps-word") || reconnect
    }

    var port: Int? {
        listener.port.map { Int($0.rawValue) }
    }

    var handshakes: [[String]] {
        state.withLock { $0.handshakes }
    }

    func start(ready: XCTestExpectation) {
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let index = state.withLock {
                $0.connections.append(connection)
                $0.handshakes.append([])
                return $0.connections.count - 1
            }
            connection.start(queue: queue)
            receive(connection, index: index)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
        state.withLock { $0.connections.forEach { $0.cancel() } }
    }

    private func receive(_ connection: NWConnection, index: Int, buffered: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            guard let self, !complete, error == nil, let data else { return }
            var pending = buffered + data
            while let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending.removeSubrange(...end)
                guard let command = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if command["Hello"] != nil {
                    connection.send(content: hello, completion: .contentProcessed { _ in })
                } else if command["RequestCurrentLayerName"] == nil, let name = command.keys.first {
                    let entry = (command["Subscribe"] as? [String]).map { "Subscribe:\($0.joined(separator: ","))" } ?? name
                    state.withLock { $0.handshakes[index].append(entry) }
                    if name == "RequestCapsWord" {
                        if changeBeforeReply {
                            send(#"{"CapsWordChanged":{"active":false}}"#, to: connection)
                        }
                        send(#"{"CapsWordState":{"active":true}}"#, to: connection)
                    }
                    if name == (supportsRequest ? "RequestCapsWord" : "Subscribe") {
                        if reconnect, index == 0 {
                            send(#"{"LayerChange":{"new":"first connection"}}"#, to: connection, close: true)
                            return
                        }
                        if sendsCapsWordEvents, !supportsRequest {
                            send(#"{"CapsWordChanged":{"active":true}}"#, to: connection)
                        }
                        if sendsCapsWordEvents, !changeBeforeReply {
                            send(#"{"CapsWordChanged":{"active":false}}"#, to: connection)
                        }
                        send(#"{"LayerChange":{"new":"done"}}"#, to: connection)
                    }
                }
            }
            receive(connection, index: index, buffered: pending)
        }
    }

    private func send(_ line: String, to connection: NWConnection, close: Bool = false) {
        connection.send(content: Data((line + "\n").utf8), completion: .contentProcessed { _ in
            if close { connection.cancel() }
        })
    }
}
