import CryptoKit
import Foundation

/// A reload that something outside the app asked for, with the rules file as
/// it was then. The command line writes the file itself and then asks the app
/// to load it. The file watcher notices that same write half a second later
/// and used to load it into the engine a second time, a few seconds into
/// whatever was being typed. The watcher now asks here first, and for the same
/// bytes gets the answer of the request instead of reloading again.
@MainActor
final class RequestedReload<Outcome: Sendable> {
    /// How long a finished request still answers for its file.
    static var lifetime: TimeInterval {
        10
    }

    private var current: (fingerprint: String, task: Task<Outcome, Never>, finished: Date?)?
    private let now: @MainActor () -> Date

    init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    /// Run a requested reload of the file with this fingerprint.
    func run(fingerprint: String?, _ reload: @escaping @MainActor @Sendable () async -> Outcome) async -> Outcome {
        let task = Task { await reload() }
        if let fingerprint { current = (fingerprint, task, nil) }
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if current?.task == task { current?.finished = now() }
        return outcome
    }

    /// The outcome of the request that loaded exactly these bytes, waiting for
    /// it if it is still running. Answers once: a later change that puts the
    /// same bytes back is a new change.
    func outcome(for fingerprint: String?) async -> Outcome? {
        guard let current, current.fingerprint == fingerprint else { return nil }
        self.current = nil
        if let finished = current.finished, now().timeIntervalSince(finished) > Self.lifetime { return nil }
        return await current.task.value
    }

    nonisolated static func fingerprint(ofFileAt path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
