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
        let server = try ListenerTestEngine(
            capabilities: capabilities, reconnect: reconnect, changeBeforeReply: changeBeforeReply
        )
        defer { server.stop() }
        let ready = expectation(description: "test engine bound to loopback")
        server.start(ready: ready)
        await fulfillment(of: [ready], timeout: 30)
        let port = try XCTUnwrap(server.port)

        let synchronized = expectation(description: "listener processed the server's final message")
        let states = OSAllocatedUnfairLock(initialState: [Bool]())
        let listener = KanataEventListener()
        await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: port),
            onLayerChange: {
                server.closeFirstConnection(after: $0)
                if $0 == "done" {
                    XCTAssertGreaterThanOrEqual(Task.currentPriority, .medium,
                                                "Live keyboard events must not run as discretionary background work")
                    synchronized.fulfill()
                }
            },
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

final class KanataReloadListenerTests: XCTestCase {
    func testTheEnginesReloadNewsIsPassedOn() async throws {
        let server = try ListenerTestEngine(
            capabilities: ["subscribe"], reconnect: false, changeBeforeReply: false,
            onSubscribe: [#"{"ConfigFileReload":{"new":"/tmp/keypath.kbd"}}"#]
        )
        defer { server.stop() }
        let ready = expectation(description: "test engine bound to loopback")
        server.start(ready: ready)
        await fulfillment(of: [ready], timeout: 30)
        let reloaded = expectation(description: "the reload reached the app")
        let listener = KanataEventListener()
        try await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: XCTUnwrap(server.port)), onLayerChange: { _ in },
            onEngineReloaded: { reloaded.fulfill() }
        )
        await fulfillment(of: [reloaded], timeout: hangLimit)
        await listener.stop()
    }
}

final class KanataSequenceListenerTests: XCTestCase {
    private let start = #"{"SeqState":{"sequence_id":1,"prefix":"","next_keys":["g"],"phase":"Started","remaining_ms":800}}"#
    private let advance = #"{"SeqState":{"sequence_id":1,"prefix":"g","next_keys":["n","p"],"phase":"Advanced","remaining_ms":800}}"#

    func testPreferenceChangesReplaceOnlyTheOptionalSubscription() async throws {
        let server = try ListenerTestEngine(
            capabilities: ["subscribe", "caps-word-changed", "seq_state_next_keys_v1", "seq-browse-v1"],
            reconnect: false, changeBeforeReply: false, onSubscribe: [start, advance]
        )
        defer { server.stop() }
        let port = try await startServer(server)
        let steps = (0 ..< 3).map { expectation(description: "processed subscription \($0)") }
        let index = OSAllocatedUnfairLock(initialState: 0)
        let hints = OSAllocatedUnfairLock(initialState: [[String]]())
        let listener = KanataEventListener()
        await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: port),
            onLayerChange: { layer in
                guard layer == "done" else { return }
                index.withLock {
                    if $0 < steps.count { steps[$0].fulfill() }
                    $0 += 1
                }
            },
            onSequenceChange: { change in hints.withLock { $0.append(change.hint?.nextKeys ?? []) } },
            sequenceHintsEnabled: false
        )
        let fixture = try await ContextHUDPreferenceFixture()
        await MainActor.run { fixture.preferences.showSequenceHints = false }
        let task = Task { await RuleCollectionsManager.followSequenceHintPreference(fixture.preferences, on: listener) }
        await fulfillment(of: [steps[0]], timeout: hangLimit)
        XCTAssertEqual(hints.withLock { $0 }, [])
        await MainActor.run { fixture.preferences.showSequenceHints = true }
        await fulfillment(of: [steps[1]], timeout: hangLimit)
        await MainActor.run { fixture.preferences.hintsSuppressedForApp = true }
        await fulfillment(of: [steps[2]], timeout: hangLimit)
        task.cancel()
        await task.value
        await fixture.remove()
        await listener.stop()
        let ordinary = "Subscribe:" + (KanataEventListener.subscribedEvents + ["CapsWordChanged"]).joined(separator: ",")
        XCTAssertEqual(server.handshakes, [[ordinary, ordinary + ",SeqState,SeqBrowse", ordinary]])
        XCTAssertEqual(hints.withLock { $0 }, [["g"], ["n", "p"], []])
    }

    func testUnversionedCapabilityKeepsTheOrdinarySubscription() async throws {
        let server = try ListenerTestEngine(
            capabilities: ["subscribe", "seq-state"],
            reconnect: false, changeBeforeReply: false, onSubscribe: [start]
        )
        defer { server.stop() }
        let port = try await startServer(server)
        let done = expectation(description: "older engine keeps layer events")
        let listener = KanataEventListener()
        await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: port),
            onLayerChange: { if $0 == "done" { done.fulfill() } },
            onSequenceChange: { _ in XCTFail("unsolicited hint") }
        )
        await fulfillment(of: [done], timeout: hangLimit)
        await listener.stop()
        XCTAssertEqual(server.handshakes, [["Subscribe:" + KanataEventListener.subscribedEvents.joined(separator: ",")]])
    }

    func testReloadDisconnectAndStopClearTheCurrentHint() async throws {
        let server = try ListenerTestEngine(
            capabilities: ["subscribe", "seq-state-next-keys-v1", "request-caps-word"],
            reconnect: true, changeBeforeReply: false, onSubscribe: [
                start, #"{"ConfigFileReload":{"new":"test.kbd"}}"#, advance,
                #"{"SeqState":{"sequence_id":2,"prefix":"","next_keys":["q"],"phase":"Started","remaining_ms":800}}"#,
            ]
        )
        defer { server.stop() }
        let port = try await startServer(server)
        let done = expectation(description: "second listener session")
        let hints = OSAllocatedUnfairLock(initialState: [[String]]())
        let listener = KanataEventListener()
        await listener.start(
            endpoint: .tcp(host: "127.0.0.1", port: port),
            onLayerChange: {
                server.closeFirstConnection(after: $0)
                if $0 == "done" { done.fulfill() }
            },
            onCapsWordChanged: { _ in },
            onSequenceChange: { change in hints.withLock { $0.append(change.hint?.nextKeys ?? []) } }
        )
        await fulfillment(of: [done], timeout: hangLimit)
        await listener.stop()
        let session = [["g"], [], ["q"], []]
        XCTAssertEqual(hints.withLock { $0 }, session + session)
    }

    private func startServer(_ server: ListenerTestEngine) async throws -> Int {
        let ready = expectation(description: "listener fixture on isolated loopback port")
        server.start(ready: ready)
        await fulfillment(of: [ready], timeout: 30)
        return try XCTUnwrap(server.port)
    }
}

private final class ListenerTestEngine: Sendable {
    private struct State: Sendable {
        var connections: [NWConnection] = []
        var handshakes: [[String]] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ListenerTestEngine.\(UUID())")
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let hello: Data
    private let reconnect: Bool
    private let sendsCapsWordEvents: Bool
    private let changeBeforeReply: Bool
    private let supportsRequest: Bool

    private let onSubscribe: [String]

    init(capabilities: [String], reconnect: Bool, changeBeforeReply: Bool, onSubscribe: [String] = []) throws {
        self.onSubscribe = onSubscribe
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        hello = try JSONSerialization.data(withJSONObject: ["HelloOk": ["capabilities": capabilities]]) + Data([10])
        self.reconnect = reconnect
        sendsCapsWordEvents = capabilities.contains("caps-word-changed") || reconnect
        self.changeBeforeReply = changeBeforeReply
        supportsRequest = capabilities.contains("request-caps-word") || reconnect
    }

    /// Nil until macOS has given it a port. Before that the listener says 0, and a test would carry on with it.
    var port: Int? {
        listener.port.flatMap { $0.rawValue == 0 ? nil : Int($0.rawValue) }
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

    /// Closing sooner can reset the connection and discard messages a slow listener has not read.
    func closeFirstConnection(after layer: String) {
        guard layer == "first connection" else { return }
        state.withLock { $0.connections.first }?.cancel()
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
                    if name == "Subscribe" {
                        for message in onSubscribe {
                            send(message, to: connection)
                        }
                    }
                    if name == "RequestCapsWord" {
                        if changeBeforeReply {
                            send(#"{"CapsWordChanged":{"active":false}}"#, to: connection)
                        }
                        send(#"{"CapsWordState":{"active":true}}"#, to: connection)
                    }
                    if name == (supportsRequest ? "RequestCapsWord" : "Subscribe") {
                        if reconnect, index == 0 {
                            send(#"{"LayerChange":{"new":"first connection"}}"#, to: connection)
                            break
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

    private func send(_ line: String, to connection: NWConnection) {
        connection.send(content: Data((line + "\n").utf8), completion: .contentProcessed { _ in })
    }
}
