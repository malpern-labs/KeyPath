import Foundation

/// Defers graceful termination until admitted runtime cleanup has returned.
/// A cleanup refusal keeps KeyPath open only when `mayStayOpen` says so; otherwise
/// it quits, with the recovery evidence retained by the lifecycle owner.
@MainActor
final class ApplicationTerminationCoordinator {
    enum Urgency: Equatable {
        /// Waits for cleanup, and may stay open when it is refused.
        case ordinary
        /// Quits whatever cleanup says, and without it after this long.
        case mustQuit(within: Duration)
    }

    private(set) var isPending = false
    private var mustQuit = false
    /// Quits without cleanup. Nil once the answer has been given.
    private var quitWithoutCleanup: (() -> Void)?

    /// A request while another is pending can only make that one more urgent: macOS can ask to
    /// restart while an ordinary Quit is still cleaning up.
    func request(
        _ urgency: Urgency = .ordinary,
        suppressStarts: @escaping @MainActor (Bool) -> Void,
        stop: @escaping @MainActor () async -> Bool,
        mayStayOpen: @escaping @MainActor () -> Bool,
        cleanupRefused: @escaping @MainActor (_ staysOpen: Bool) -> Void,
        finish: @escaping @MainActor () async -> Void,
        reply: @escaping @MainActor (Bool) -> Void
    ) {
        guard !isPending else {
            apply(urgency)
            return
        }
        isPending = true
        mustQuit = false
        quitWithoutCleanup = {
            cleanupRefused(false)
            reply(true)
        }
        // Invalidate queued starts before the first asynchronous hop.
        suppressStarts(true)
        apply(urgency)
        Task { @MainActor in
            let stopped = await stop()
            guard quitWithoutCleanup != nil else { return }
            quitWithoutCleanup = nil
            // Read after the await too: an update may have become staged while
            // cleanup was waiting for lifecycle admission.
            let staysOpen = !stopped && !mustQuit && mayStayOpen()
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

    private func apply(_ urgency: Urgency) {
        guard case let .mustQuit(limit) = urgency, !mustQuit else { return }
        mustQuit = true
        Task { @MainActor in
            try? await Task.sleep(for: limit)
            guard let quit = quitWithoutCleanup else { return }
            quitWithoutCleanup = nil
            quit()
        }
    }
}
