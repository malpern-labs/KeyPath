import Foundation
import KeyPathCore
import Network
import Synchronization

// MARK: - Connection Management

extension KanataTCPClient {
    // MARK: - Connection Lifecycle

    /// Only the one whose turn it is connects, so there is never a second attempt beside it.
    private func ensureConnectionCore(within seconds: TimeInterval) async throws -> NWConnection {
        // Return existing connection if ready
        if let connection, connection.state == .ready {
            AppLogger.shared.log("🔌 [TCP] Reusing existing connection (state=\(connection.state))")
            return connection
        }

        // Log if we have a connection but it's not ready
        if let connection {
            AppLogger.shared.log("🔌 [TCP] Existing connection not ready (state=\(connection.state)), creating new one")
            close(connection) // With what was left unread on it.
        } else {
            AppLogger.shared.log("🔌 [TCP] No existing connection, creating new one")
        }

        // No running worker: fail now. Never fall back to another endpoint.
        guard let target = endpoint.resolve() else {
            throw KeyPathError.communication(.connectionFailed(reason: "engine is not running"))
        }

        AppLogger.shared.log("🔌 [TCP] Creating new connection to \(endpoint)")
        let newConnection = NWConnection(to: target, using: .tcp)

        connection = newConnection

        // Network sometimes says nothing when a connection is cancelled as it starts, so
        // cancelling, closing and the time limit each end the wait themselves.
        let attempt = ConnectionAttempt(newConnection)
        connecting = attempt
        defer { if connecting === attempt { connecting = nil } }
        attempt.start()
        let limit = Task {
            try await Task.sleep(for: .seconds(max(0, seconds)))
            attempt.end(KeyPathError.communication(.timeout))
        }
        defer { limit.cancel() }
        return try await withTaskCancellationHandler {
            try await attempt.ready()
        } onCancel: {
            attempt.end(CancellationError())
        }
    }

    // MARK: - Send Serialization

    /// Send one request and read its whole answer, in one turn.
    ///
    /// The turn starts before connecting and ends after `answer` has read the last line, so
    /// nobody else can close this connection, read a line of this answer or go first.
    /// `answer` must not send. If anything fails, the connection is closed: what is left
    /// on it belongs to this request.
    /// - Parameter limit: The longest the first line may take, retry included, once the turn has come.
    func send<Answer>(
        _ data: Data, within limit: TimeInterval? = nil, retrying: Bool = true,
        reading answer: (NWConnection, Data) async throws -> Answer
    ) async throws -> Answer {
        try await takeTurn()
        defer { giveUpTurn() }
        let closings = closings
        let end = limit.map { CFAbsoluteTimeGetCurrent() + $0 } ?? .infinity
        do {
            return try await exchange(data, until: end, reading: answer)
        } catch let failure as NoFirstLine {
            guard retrying, closings == self.closings, shouldRetry(failure.cause),
                  CFAbsoluteTimeGetCurrent() + retryBackoffSeconds < end else { throw failure.cause }
            AppLogger.shared.debug("🌐 [TCP] send retry after backoff: \(failure.cause)")
            try await Task.sleep(for: .seconds(retryBackoffSeconds))
            guard closings == self.closings else { throw failure.cause }
            do {
                return try await exchange(data, until: end, reading: answer)
            } catch let failure as NoFirstLine {
                throw failure.cause
            }
        }
    }

    /// Nothing came back, so the request may be sent again.
    private struct NoFirstLine: Error {
        let cause: Error
    }

    private func exchange<Answer>(
        _ data: Data, until end: CFAbsoluteTime, reading answer: (NWConnection, Data) async throws -> Answer
    ) async throws -> Answer {
        let connection: NWConnection
        do {
            connection = try await ensureConnectionCore(within: min(timeout, end - CFAbsoluteTimeGetCurrent()))
        } catch {
            throw NoFirstLine(cause: error)
        }
        return try await withTaskCancellationHandler {
            let firstLine: Data
            do {
                firstLine = try await firstResponse(to: data, on: connection, within: min(timeout, end - CFAbsoluteTimeGetCurrent()))
            } catch {
                close(connection)
                throw NoFirstLine(cause: error)
            }
            do {
                return try await answer(connection, firstLine)
            } catch {
                close(connection)
                throw error
            }
        } onCancel: {
            connection.cancel()
        }
    }

    /// Take a turn on the connection. `send` is the only caller.
    ///
    /// Uses FIFO handoff semantics with cancellation cleanup to avoid orphaned continuations.
    private func takeTurn() async throws {
        try Task.checkCancellation()
        if !isSending {
            isSending = true
            return
        }

        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                sendWaiters.append(SendWaiter(id: waiterId, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelSendWaiter(id: waiterId) }
        }

        do {
            try Task.checkCancellation()
        } catch {
            // This waiter already received the handoff; pass it forward.
            giveUpTurn()
            throw error
        }
    }

    /// Give the turn to the next waiter, if there is one.
    private func giveUpTurn() {
        guard isSending else { return }
        if sendWaiters.isEmpty {
            isSending = false
            return
        }
        // Keep isSending=true while handing off to the next waiter.
        let next = sendWaiters.removeFirst()
        next.continuation.resume()
    }

    private func cancelSendWaiter(id: UUID) {
        guard let index = sendWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = sendWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    func stateString(_ state: NWConnection.State?) -> String {
        guard let state else { return "nil" }
        switch state {
        case .setup: return "setup"
        case .waiting: return "waiting"
        case .preparing: return "preparing"
        case .ready: return "ready"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        @unknown default: return "unknown"
        }
    }

    /// Close the connection an exchange used. Another one may be in use by now; it is left alone.
    func close(_ used: NWConnection) {
        used.cancel()
        if let connecting, connecting.connection === used {
            connecting.end(KeyPathError.communication(.connectionFailed(reason: "Connection closed")))
        }
        guard connection === used else { return }
        AppLogger.shared.log("🔌 [TCP] Closing connection (state=\(stateString(used.state)))")
        connection = nil
        readBuffer.removeAll()
        cachedHello = nil // The next connection may reach a newer engine.
    }

    /// The owner is done with this client. Whoever is still waiting for a turn is told so;
    /// the one whose turn it is sees its connection close, and gives the turn up itself without trying again.
    func cancelInflightAndCloseConnection() {
        closings += 1
        if let connection { close(connection) }
        let waiters = sendWaiters
        sendWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: KeyPathError.communication(.connectionFailed(reason: "Connection closed")))
        }
    }

    func shouldRetry(_ error: Error) -> Bool {
        if let kpe = error as? KeyPathError {
            switch kpe {
            case .communication(.timeout), .communication(.connectionFailed):
                return true
            default:
                return false
            }
        }
        return false
    }
}

/// One connection being made. The first to end it decides the result, and the wait for it
/// always ends, whether or not Network reports the connection's last state.
final class ConnectionAttempt: Sendable {
    private enum Progress {
        case connecting
        case waiting(CheckedContinuation<NWConnection, Error>)
        case ended(Result<NWConnection, Error>)
    }

    let connection: NWConnection
    private let progress = Mutex(Progress.connecting)

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            AppLogger.shared.log("🔌 [TCP] Connection state changed: \(state)")
            guard let self else { return }
            switch state {
            case .ready: finish(.success(connection))
            case let .failed(error): end(KeyPathError.communication(.connectionFailed(reason: error.localizedDescription)))
            case .cancelled: end(KeyPathError.communication(.connectionFailed(reason: "Connection cancelled")))
            default: break
            }
        }
        connection.start(queue: .global())
    }

    /// Returns once it is ready, and throws what ended it otherwise. Call it once.
    func ready() async throws -> NWConnection {
        try await withCheckedThrowingContinuation { continuation in
            let result: Result<NWConnection, Error>? = progress.withLock { progress in
                if case let .ended(result) = progress { return result }
                progress = .waiting(continuation)
                return nil
            }
            if let result { continuation.resume(with: result) }
        }
    }

    /// Give up on it. Does nothing once it is ready, or has already ended.
    func end(_ error: Error) {
        if finish(.failure(error)) { connection.cancel() }
    }

    @discardableResult
    private func finish(_ result: Result<NWConnection, Error>) -> Bool {
        let (isFirst, waiting): (Bool, CheckedContinuation<NWConnection, Error>?) = progress.withLock { progress in
            switch progress {
            case .ended: return (false, nil)
            case .connecting: progress = .ended(result); return (true, nil)
            case let .waiting(continuation): progress = .ended(result); return (true, continuation)
            }
        }
        waiting?.resume(with: result)
        return isFirst
    }
}
