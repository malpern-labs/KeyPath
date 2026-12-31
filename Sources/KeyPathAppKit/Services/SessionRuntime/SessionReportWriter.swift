import Foundation
import KeyPathCore
import Synchronization

/// Writes the worker's report file. Heartbeats are written in the background,
/// because a busy disk must not hold up the thread that receives keys. Only the
/// newest waiting heartbeat is kept.
final class SessionReportWriter: Sendable {
    typealias Write = @Sendable (SessionRuntimeReport) throws -> Void

    private let queue = DispatchQueue(label: "com.keypath.session-report", qos: .userInitiated)
    private let waiting = Mutex<SessionRuntimeReport?>(nil)
    private let writeFile: Write
    private let written = Mutex(Date.distantPast)
    private let ledgerFile = Mutex<SessionHeldKeyLedger.File?>(nil)
    private let onFailure: @Sendable () -> Void

    /// `onFailure` runs on the writer's queue when a heartbeat cannot be written.
    init(write: @escaping Write, onFailure: @escaping @Sendable () -> Void) {
        writeFile = write
        self.onFailure = onFailure
    }

    /// The timestamp of the newest report the app can read. A stalled disk leaves
    /// it behind the reports that are waiting.
    var lastWritten: Date {
        written.withLock { $0 }
    }

    private func write(_ report: SessionRuntimeReport) throws {
        try writeFile(report)
        written.withLock { $0 = report.timestamp }
    }

    /// Every heartbeat from now on also keeps this file, and fails if it is gone.
    func keep(_ file: SessionHeldKeyLedger.File) {
        ledgerFile.withLock { $0 = file }
    }

    func writeInBackground(_ report: SessionRuntimeReport) {
        let isScheduled = waiting.withLock { waiting in
            defer { waiting = report }
            return waiting != nil
        }
        guard !isScheduled else { return }
        queue.async { [self] in
            let next = waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            guard let next else { return }
            do {
                try write(next)
                try ledgerFile.withLock { $0 }?.keep()
            } catch { onFailure() }
        }
    }

    /// Returns once `report` is written. A waiting heartbeat is dropped and one
    /// already being written finishes first, so neither can replace this report.
    func writeNow(_ report: SessionRuntimeReport) throws {
        waiting.withLock { $0 = nil }
        try queue.sync { try write(report) }
    }

    /// For tests.
    func waitUntilIdle() {
        queue.sync {}
    }

    static func replaceFile(at url: URL) -> Write {
        { report in
            try JSONEncoder().encode(report).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
