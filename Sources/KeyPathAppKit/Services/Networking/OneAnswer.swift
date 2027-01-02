import Foundation
import KeyPathCore
import Network
import Synchronization

/// Waits for an answer that arrives in a callback. The first one counts and later ones are ignored.
///
/// Network sometimes never calls back, for example when a connection is cancelled as it
/// starts. So the wait also ends when its task is cancelled or its time is up. Wait for
/// every Network callback with this, never with a continuation of your own.
final class OneAnswer<Value: Sendable>: Sendable {
    private enum Progress {
        case open
        case waited(CheckedContinuation<Value, Error>)
        case given(Result<Value, Error>)
    }

    private let progress = Mutex(Progress.open)

    /// Returns false when an answer was already given.
    @discardableResult
    func give(_ result: Result<Value, Error>) -> Bool {
        let (isFirst, waiting): (Bool, CheckedContinuation<Value, Error>?) = progress.withLock { progress in
            switch progress {
            case .given: return (false, nil)
            case .open: progress = .given(result); return (true, nil)
            case let .waited(continuation): progress = .given(result); return (true, continuation)
            }
        }
        waiting?.resume(with: result)
        return isFirst
    }

    /// Call it once. Throws `OperationTimeoutError` when `limit` seconds pass first.
    func value(within limit: TimeInterval? = nil) async throws -> Value {
        let timer = limit.map { limit in
            Task {
                try await Task.sleep(for: .seconds(max(0, limit)))
                give(.failure(OperationTimeoutError()))
            }
        }
        defer { timer?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let given: Result<Value, Error>? = progress.withLock { progress in
                    if case let .given(result) = progress { return result }
                    progress = .waited(continuation)
                    return nil
                }
                if let given { continuation.resume(with: given) }
            }
        } onCancel: {
            give(.failure(CancellationError()))
        }
    }
}

/// One connection being made.
final class ConnectionAttempt: Sendable {
    let connection: NWConnection
    /// Says only that it is ready. Keeping the connection here would keep it alive for good.
    private let answer = OneAnswer<Void>()

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// - Parameter failsWhenWaiting: Fail when nobody answers there, instead of waiting for someone to.
    func start(queue: DispatchQueue = .global(), failsWhenWaiting: Bool = false) {
        connection.stateUpdateHandler = { [weak connection, answer] state in
            AppLogger.shared.log("🔌 [TCP] Connection state changed: \(state)")
            switch state {
            case .ready:
                answer.give(.success(()))
            case let .failed(error):
                answer.give(.failure(KeyPathError.communication(.connectionFailed(reason: error.localizedDescription))))
                connection?.cancel()
            case let .waiting(error) where failsWhenWaiting:
                if answer.give(.failure(KeyPathError.communication(.connectionFailed(reason: error.localizedDescription)))) {
                    connection?.cancel()
                }
            case .cancelled:
                answer.give(.failure(KeyPathError.communication(.connectionFailed(reason: "Connection cancelled"))))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// Returns once it is ready. Otherwise it is closed, and this throws what ended it.
    func ready(within limit: TimeInterval) async throws -> NWConnection {
        do {
            try await answer.value(within: limit)
            return connection
        } catch {
            connection.cancel()
            if error is OperationTimeoutError { throw KeyPathError.communication(.timeout) }
            throw error
        }
    }

    /// Give up on it. Does nothing once it is ready.
    func end(_ error: Error) {
        if answer.give(.failure(error)) { connection.cancel() }
    }
}
