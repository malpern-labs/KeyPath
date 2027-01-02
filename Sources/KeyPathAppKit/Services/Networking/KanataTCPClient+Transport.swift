import Foundation
import KeyPathCore
import Network

// MARK: - Core Send/Receive

extension KanataTCPClient {
    /// The first line that answers this request. Called by `send`, which holds the turn.
    func firstResponse(to data: Data, on connection: NWConnection, within seconds: TimeInterval) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            // Main send/receive task
            group.addTask {
                try await self.sendAndReceive(on: connection, data: data)
            }

            // Timeout task
            group.addTask {
                try await Task.sleep(for: .seconds(max(0, seconds)))
                await self.close(connection)
                throw KeyPathError.communication(.timeout)
            }

            // Return first result and cancel other task
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    /// Read newline-delimited data from connection
    /// Returns exactly ONE complete line (ending with \n) from the connection.
    /// Uses a persistent buffer to handle cases where Kanata sends multiple
    /// lines in a single TCP packet.
    func readUntilNewline(on connection: NWConnection, timeout seconds: TimeInterval? = nil) async throws -> Data {
        // Validate connection is ready before attempting read
        guard connection.state == .ready else {
            AppLogger.shared.log("❌ [TCP] readUntilNewline called on non-ready connection (state=\(connection.state))")
            throw KeyPathError.communication(.connectionFailed(reason: "Connection not ready: \(connection.state)"))
        }

        let maxLength = 65536

        // Check if we already have a complete line in the buffer
        if let (line, remaining) = extractFirstLine(from: readBuffer) {
            readBuffer = remaining
            AppLogger.shared.debug("🔌 [TCP] Returning buffered line (\(line.count) bytes, \(remaining.count) bytes remaining)")
            return line
        }

        var accumulated = readBuffer
        let deadline = seconds.map { CFAbsoluteTimeGetCurrent() + $0 }

        // No complete line in buffer, need to read from connection
        while true {
            let remaining: TimeInterval?
            if let deadline {
                let timeLeft = deadline - CFAbsoluteTimeGetCurrent()
                guard timeLeft > 0 else {
                    close(connection)
                    throw OperationTimeoutError()
                }
                remaining = timeLeft
            } else {
                remaining = nil
            }

            let chunk: (content: Data?, isComplete: Bool)
            do {
                chunk = try await receiveChunk(on: connection, maxLength: maxLength, timeout: remaining)
            } catch let error as OperationTimeoutError {
                close(connection)
                throw error
            }

            if let content = chunk.content {
                accumulated.append(content)
            }

            if chunk.isComplete {
                // Connection closed - return what we have if we have data, otherwise error
                if accumulated.isEmpty {
                    throw KeyPathError.communication(.connectionFailed(reason: "Connection closed"))
                }
            }

            // Check if we have a complete line now
            if let (line, remaining) = extractFirstLine(from: accumulated) {
                // Store remaining data back in the persistent buffer
                readBuffer = remaining
                AppLogger.shared.debug("🔌 [TCP] Returning line (\(line.count) bytes, \(remaining.count) bytes remaining in buffer)")
                return line
            }

            // If we've accumulated too much without a newline, something is wrong
            if accumulated.count >= maxLength {
                throw KeyPathError.communication(
                    .connectionFailed(reason: "Response too large or malformed")
                )
            }

            if chunk.isComplete, !accumulated.isEmpty {
                readBuffer.removeAll()
                return accumulated
            }
        }
    }

    /// Receive one TCP chunk with an optional real-time deadline. Whoever asked closes the connection
    /// when this throws, so what arrives too late is never read as part of another answer.
    private func receiveChunk(
        on connection: NWConnection,
        maxLength: Int,
        timeout seconds: TimeInterval?
    ) async throws -> (content: Data?, isComplete: Bool) {
        let answer = OneAnswer<(content: Data?, isComplete: Bool)>()
        connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { content, _, isComplete, error in
            if let error {
                answer.give(.failure(KeyPathError.communication(.connectionFailed(reason: error.localizedDescription))))
            } else {
                answer.give(.success((content, isComplete)))
            }
        }
        return try await answer.value(within: seconds)
    }

    /// Extract the first complete line (up to and including \n) from data.
    /// Returns the line and the remaining data, or nil if no complete line exists.
    /// Internal visibility for unit testing.
    nonisolated func extractFirstLine(from data: Data) -> (line: Data, remaining: Data)? {
        guard let newlineIndex = data.firstIndex(of: 0x0A) else {
            return nil
        }
        let lineEndIndex = data.index(after: newlineIndex)
        let line = Data(data.prefix(upTo: lineEndIndex))
        let remaining = Data(data.suffix(from: lineEndIndex))
        return (line, remaining)
    }

    /// Core TCP send/receive implementation with request_id matching
    /// Falls back to broadcast draining if server doesn't support request_id
    func sendAndReceive(on connection: NWConnection, data: Data) async throws -> Data {
        // Extract request_id from the outgoing message (if present)
        let sentRequestId = extractRequestId(from: data)

        let sent = OneAnswer<Void>()
        connection.send(content: data, completion: .contentProcessed { error in
            if let error {
                sent.give(.failure(KeyPathError.communication(.connectionFailed(reason: error.localizedDescription))))
            } else {
                sent.give(.success(()))
            }
        })
        try await sent.value()

        let start = CFAbsoluteTimeGetCurrent()
        let deadline = start + timeout

        // If we sent a request_id, match responses by request_id
        // Otherwise fall back to old broadcast draining behavior
        while true {
            // Time-bound drain: under heavy broadcast load (typing), the response can be
            // queued behind lots of KeyInput events. A fixed read-count limit causes
            // false "invalidResponse" errors, so we drain until we get a real response
            // or hit the overall timeout.
            let now = CFAbsoluteTimeGetCurrent()
            if now >= deadline {
                throw KeyPathError.communication(.timeout)
            }
            let remaining = max(0.05, deadline - now)
            let responseData = try await readUntilNewline(
                on: connection,
                timeout: remaining
            )

            // First check: is this a command response?
            if !isCommandResponse(responseData) {
                AppLogger.shared.pressedKey(
                    "🔄 [TCP] Skipping broadcast: \(String(decoding: responseData.prefix(100), as: UTF8.self))"
                )
                continue // Read next line
            }

            // Second check: if we sent request_id, verify it matches
            if let sentId = sentRequestId {
                if let responseId = extractRequestId(from: responseData) {
                    if responseId == sentId {
                        // Perfect match - this is our response
                        AppLogger.shared.debug("✅ [TCP] Matched response by request_id=\(sentId)")
                        return responseData
                    } else {
                        // Response has request_id but it doesn't match - skip it
                        if let msgStr = String(data: responseData, encoding: .utf8) {
                            AppLogger.shared.log(
                                "🔄 [TCP] Skipping mismatched response (expected=\(sentId), got=\(responseId)): \(msgStr.prefix(100))"
                            )
                        }
                        continue
                    }
                } else {
                    // We sent request_id but response doesn't have one.
                    // Since it already passed isCommandResponse(), accept it —
                    // the server just doesn't echo request_id for this command type.
                    if let msgStr = String(data: responseData, encoding: .utf8) {
                        AppLogger.shared.debug(
                            "✅ [TCP] Accepting command response without request_id (sent=\(sentId)): \(msgStr.prefix(100))"
                        )
                    }
                    return responseData
                }
            }

            // No request_id matching - got a response that's not a broadcast
            return responseData
        }
    }
}
