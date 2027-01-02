import Foundation

/// Defers graceful termination until admitted runtime cleanup has returned.
/// A cleanup refusal keeps KeyPath open only when `mayStayOpen` says so; otherwise
/// it quits, with the recovery evidence retained by the lifecycle owner.
@MainActor
final class ApplicationTerminationCoordinator {
    private(set) var isPending = false

    /// - Parameter patience: How long to wait for cleanup before quitting without it. Nil waits for it to return.
    func request(
        suppressStarts: @escaping @MainActor (Bool) -> Void,
        stop: @escaping @MainActor () async -> Bool,
        mayStayOpen: @escaping @MainActor () -> Bool,
        patience: Duration? = nil,
        cleanupRefused: @escaping @MainActor (_ staysOpen: Bool) -> Void,
        finish: @escaping @MainActor () async -> Void,
        reply: @escaping @MainActor (Bool) -> Void
    ) {
        guard !isPending else { return }
        isPending = true
        var isDecided = false
        // Invalidate queued starts before the first asynchronous hop.
        suppressStarts(true)
        if let patience {
            Task { @MainActor in
                try? await Task.sleep(for: patience)
                guard !isDecided else { return }
                isDecided = true
                cleanupRefused(false)
                reply(true)
            }
        }
        Task { @MainActor in
            let stopped = await stop()
            guard !isDecided else { return }
            isDecided = true
            // Read after the await too: an update may have become staged while
            // cleanup was waiting for lifecycle admission.
            let staysOpen = !stopped && mayStayOpen()
            if !stopped { cleanupRefused(staysOpen) }
            if staysOpen {
                isPending = false
                suppressStarts(false)
                reply(false)
                return
            }
            if !stopped {
                // Do not introduce a plugin-flush suspension where an update could
                // become staged after this refusal decision. Process exit closes
                // windows automatically.
                reply(true)
                return
            }
            // Keep starts suppressed through plugin flushing and process exit.
            await finish()
            reply(true)
        }
    }
}
