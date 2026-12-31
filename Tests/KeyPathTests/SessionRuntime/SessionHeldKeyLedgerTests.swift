import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
import Synchronization
import Testing

/// Dropped letters under a busy disk: every press used to wait for a file write
/// on the thread that receives keys (docs/bugs/2026-12-29-session-tap-starvation.md).
@Suite("Session held key ledger")
struct SessionHeldKeyLedgerTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("held-keys-\(UUID().uuidString)")
        var report: URL {
            url.appendingPathComponent("report.json")
        }

        var ledger: URL {
            SessionHeldKeyLedger.url(besideReport: report)
        }

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private func report(_ inputs: UInt64 = 0, state: SessionRuntimeReport.State = .running,
                        held: [UInt32] = [], ledger: SessionHeldKeyLedger? = nil) -> SessionRuntimeReport
    {
        var report = SessionRuntimeReport(
            nonce: "launch", pid: 100, uid: 501, state: state, accessibility: true, effectiveInputAccess: true,
            tapActive: true, inputCount: inputs, outputCount: 0,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(inputs)), heldOutputUsages: held
        )
        report.heldKeyFile = ledger?.file.id
        return report
    }

    @Test func readersSeeTheKeysHeldNowRatherThanAtTheLastHeartbeat() throws {
        let folder = try Folder()
        try SessionReportWriter.replaceFile(at: folder.report)(report(held: [9]))
        let reader = SessionReportReader(url: folder.report)
        #expect(reader.read()?.heldOutputUsages == [9])

        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        try SessionReportWriter.replaceFile(at: folder.report)(report(held: [9], ledger: ledger))
        #expect(reader.read()?.heldOutputUsages == [])
        for held: [UInt32] in [[4, 225], [4], [], (0 ..< 256).filter { SessionKeyMap.outputKeyCode(forUsage: $0) != nil }] {
            ledger.publish(held)
            #expect(reader.read()?.heldOutputUsages == held)
        }
        for url in [folder.report, folder.ledger] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func aCopyTakenDuringAnUpdateIsReadAgain() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        ledger.publish([4, 5])
        let before = try Data(contentsOf: folder.ledger)
        ledger.publish([6])
        ledger.publish([7, 8])
        // The header was copied before two updates and the keys after them.
        var mixed = try Data(contentsOf: folder.ledger)
        mixed.replaceSubrange(0 ..< 8, with: before.prefix(8))
        mixed[8 + (SessionHeldKeyLedger.capacity + 1) * 4 + 4] = 99
        var copies = [mixed]
        let held = SessionHeldKeyLedger.heldUsages {
            copies.isEmpty ? try? Data(contentsOf: folder.ledger) : copies.removeFirst()
        }
        #expect(held == [7, 8])

        // Changing on every read never settles, so there is no answer to give.
        #expect(SessionHeldKeyLedger.heldUsages {
            ledger.publish([9])
            return try? Data(contentsOf: folder.ledger)
        } == nil)
    }

    @Test func heartbeatsKeepTheLedgerAndNoticeWhenItIsGone() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        let failures = Mutex(0)
        let writer = SessionReportWriter(write: SessionReportWriter.replaceFile(at: folder.report)) {
            failures.withLock { $0 += 1 }
        }
        func date() throws -> Date? {
            try FileManager.default.attributesOfItem(atPath: folder.ledger.path)[.modificationDate] as? Date
        }
        let old = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.ledger.path)
        // Until the worker owns the file, writing a report leaves it alone.
        writer.writeInBackground(report(1))
        try writer.writeNow(report(2))
        #expect(try date() == old)

        writer.keep(ledger.file)
        writer.writeInBackground(report(3))
        writer.waitUntilIdle()
        #expect(try #require(try date()) > old)
        #expect(failures.withLock { $0 } == 0)

        // Without its file a crash would leave no record, so the worker must stop.
        try FileManager.default.removeItem(at: folder.ledger)
        writer.writeInBackground(report(4))
        writer.waitUntilIdle()
        #expect(failures.withLock { $0 } == 1)
    }

    @Test func anUnfinishedUpdateLeavesThePreviousRecord() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        let reader = try #require(SessionHeldKeyLedger.Reader(url: folder.ledger, id: ledger.file.id))
        ledger.publish([4])
        ledger.publish([5])
        // The worker died while filling the spare slot, before naming it current.
        let file = try FileHandle(forUpdating: folder.ledger)
        let data = try Data(contentsOf: folder.ledger)
        let current = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        try file.seek(toOffset: UInt64(8 + Int((current + 1) & 1) * (SessionHeldKeyLedger.capacity + 1) * 4))
        try file.write(contentsOf: Data(repeating: 0xFF, count: 40))
        try file.close()
        #expect(reader.heldUsages == [5])
        ledger.publish([6, 7])
        #expect(reader.heldUsages == [6, 7])
    }

    /// The rest of the record can be sound with one key in it that can't exist.
    /// Caps Lock (57) is never posted, so it can't be held either.
    @Test func aDamagedLedgerFallsBackToTheReport() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        try SessionReportWriter.replaceFile(at: folder.report)(report(held: [225], ledger: ledger))
        let reader = SessionReportReader(url: folder.report)
        for damaged: UInt32 in [.max, 0, 57, 256] {
            ledger.publish([4, damaged])
            #expect(reader.read()?.heldOutputUsages == [225])
        }
        ledger.publish([4])
        #expect(reader.read()?.heldOutputUsages == [4])
        for contents in [Data(), Data("not a ledger".utf8), Data(count: 2064), Data(repeating: 0xFF, count: 2064)] {
            // In place, so it is still the worker's file.
            let file = try FileHandle(forWritingTo: folder.ledger)
            try file.truncate(atOffset: 0)
            try file.write(contentsOf: contents)
            try file.close()
            #expect(reader.read()?.heldOutputUsages == [225])
            #expect(throws: POSIXError.self) { try SessionHeldKeyLedger(creating: folder.ledger) }
        }
    }

    /// A worker that finds a record already there fails to start. It never held
    /// those keys, and what is down now belongs to the user.
    @Test func onlyARunningWorkersLedgerIsUsed() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        ledger.publish([225])
        let write = SessionReportWriter.replaceFile(at: folder.report)
        for state: SessionRuntimeReport.State in [.failed, .starting, .stopped] {
            try write(report(state: state, held: [9], ledger: ledger))
            #expect(SessionReportReader(url: folder.report).read()?.heldOutputUsages == [9])
        }
        try write(report(held: [9]))
        #expect(SessionReportReader(url: folder.report).read()?.heldOutputUsages == [9])
    }

    @Test func recoveryKeepsTheExactKeysWhenTheFileIsDeletedOrReplaced() throws {
        for isReplaced in [false, true] {
            let folder = try Folder()
            let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
            try ledger.file.keep()
            try SessionReportWriter.replaceFile(at: folder.report)(report(held: [9], ledger: ledger))
            let reader = SessionReportReader(url: folder.report)
            #expect(reader.read()?.heldOutputUsages == [])
            let empty = try Data(contentsOf: folder.ledger)
            try FileManager.default.removeItem(at: folder.ledger)
            // A valid record with no keys, at the original path.
            if isReplaced { try empty.write(to: folder.ledger) }
            #expect(throws: POSIXError.self) { try ledger.file.keep() }
            // The worker presses Shift and dies before another heartbeat.
            ledger.publish([225])
            #expect(reader.read()?.heldOutputUsages == [225])
            // Opened too late, the other file is refused.
            #expect(SessionReportReader(url: folder.report).read()?.heldOutputUsages == [9])
        }
    }

    @Test func heartbeatsDoNotWaitForAStalledDiskAndOnlyTheNewestIsKept() throws {
        let started = DispatchSemaphore(value: 0), disk = DispatchSemaphore(value: 0), written = Mutex<[UInt64]>([])
        let writer = SessionReportWriter(write: { report in
            started.signal()
            if report.inputCount == 1 { disk.wait() }
            written.withLock { $0.append(report.inputCount) }
        }, onFailure: {})
        writer.writeInBackground(report(1))
        started.wait()
        // The disk is stalled. These calls return anyway, or the test never ends.
        for count: UInt64 in 2 ... 50 {
            writer.writeInBackground(report(count))
        }
        #expect(written.withLock { $0 } == [])
        // The app has not seen any of these, so they do not count as fresh.
        #expect(writer.lastWritten == .distantPast)
        disk.signal()
        started.wait()
        try writer.writeNow(report(51))
        #expect(writer.lastWritten == report(51).timestamp)
        #expect(written.withLock { $0 } == [1, 50, 51])
    }

    @Test func aFinalReportIsNeverReplacedByAnEarlierHeartbeat() throws {
        let started = DispatchSemaphore(value: 0), disk = DispatchSemaphore(value: 0)
        let written = Mutex<[SessionRuntimeReport.State]>([])
        let writer = SessionReportWriter(write: { report in
            started.signal()
            if report.inputCount == 1 { disk.wait() }
            written.withLock { $0.append(report.state) }
        }, onFailure: {})
        writer.writeInBackground(report(1))
        started.wait()
        writer.writeInBackground(report(2))
        DispatchQueue.global().async { disk.signal() }
        try writer.writeNow(report(3, state: .stopped))
        #expect(written.withLock { $0 }.last == .stopped)
        // Anything still queued would run before this does.
        try writer.writeNow(report(4, state: .failed))
        #expect(written.withLock { $0 }.suffix(2) == [.stopped, .failed])
    }

    @Test func aFailedHeartbeatIsReported() async {
        await withCheckedContinuation { failed in
            let writer = SessionReportWriter(write: { _ in throw CocoaError(.fileWriteOutOfSpace) },
                                             onFailure: { failed.resume() })
            writer.writeInBackground(report())
        }
    }
}
