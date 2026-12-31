import CoreGraphics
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
        #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [9])

        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        try SessionReportWriter.replaceFile(at: folder.report)(report(held: [9], ledger: ledger))
        #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [])
        for held: [UInt32] in [[4, 225], [4], [], (0 ..< 256).filter { SessionKeyMap.outputKeyCode(forUsage: $0) != nil }] {
            ledger.publish(held)
            #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == held)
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
        ledger.publish([4])
        ledger.publish([5])
        // The worker died while filling the spare slot, before naming it current.
        let file = try FileHandle(forUpdating: folder.ledger)
        let data = try Data(contentsOf: folder.ledger)
        let current = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        try file.seek(toOffset: UInt64(8 + Int((current + 1) & 1) * (SessionHeldKeyLedger.capacity + 1) * 4))
        try file.write(contentsOf: Data(repeating: 0xFF, count: 40))
        try file.close()
        #expect(SessionHeldKeyLedger.heldUsages(at: folder.ledger, id: ledger.file.id) == [5])
        ledger.publish([6, 7])
        #expect(SessionHeldKeyLedger.heldUsages(at: folder.ledger, id: ledger.file.id) == [6, 7])
    }

    @Test func anUnusableLedgerFallsBackToTheReport() throws {
        let folder = try Folder()
        try SessionReportWriter.replaceFile(at: folder.report)(report(held: [9]))
        for contents in [Data(), Data("not a ledger".utf8), Data(count: 2064), Data(repeating: 0xFF, count: 2064)] {
            try contents.write(to: folder.ledger)
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.ledger.path)
            let id = try #require(attributes[.systemFileNumber] as? UInt64)
            #expect(SessionHeldKeyLedger.heldUsages(at: folder.ledger, id: id) == nil)
            var last = report(held: [9])
            last.heldKeyFile = id
            try SessionReportWriter.replaceFile(at: folder.report)(last)
            #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [9])
            #expect(throws: POSIXError.self) { try SessionHeldKeyLedger(creating: folder.ledger) }
        }
    }

    /// The heartbeat may predate a Shift press, so its list alone could leave
    /// Shift down after a crash.
    @Test func withoutALedgerRecoveryAlsoReleasesEveryModifier() throws {
        let folder = try Folder()
        let last = report(held: [9, 225])
        #expect(last.usagesToRelease(reportURL: folder.report) == [[9, 225]] + (224 ... 231).filter { $0 != 225 }.map { [$0] })
        try Data("not a ledger".utf8).write(to: folder.ledger)
        #expect(last.usagesToRelease(reportURL: folder.report) == [[9, 225]] + (224 ... 231).filter { $0 != 225 }.map { [$0] })
        // Startup failed, for example on Secure Input, before any key was held.
        // A modifier that is down now is the user's.
        #expect(report(state: .failed).usagesToRelease(reportURL: folder.report) == [[]])
        #expect(report(state: .starting).usagesToRelease(reportURL: folder.report) == [[]])
        #expect(report(state: .failed, held: [9]).usagesToRelease(reportURL: folder.report) == [[9]])
        try FileManager.default.removeItem(at: folder.ledger)
        // A worker that finds a record already there fails to start. It never
        // held those keys, so neither reading nor recovery may use them.
        let leftover = try SessionHeldKeyLedger(creating: folder.ledger)
        leftover.publish([225])
        #expect(throws: POSIXError.self) { try SessionHeldKeyLedger(creating: folder.ledger) }
        try SessionReportWriter.replaceFile(at: folder.report)(report(state: .failed))
        #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [])
        #expect(report(state: .failed).usagesToRelease(reportURL: folder.report) == [[]])
        try FileManager.default.removeItem(at: folder.ledger)
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        ledger.publish([4])
        #expect(report(held: [9, 225], ledger: ledger).usagesToRelease(reportURL: folder.report) == [[4]])
    }

    /// The worker died before a heartbeat could mention the press.
    @Test @MainActor func recoveryReleasesAKeyPressedAfterTheLastHeartbeat() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        try SessionReportWriter.replaceFile(at: folder.report)(report(ledger: ledger))
        ledger.publish([4])
        let data = try Data(contentsOf: folder.report)
        let last = try JSONDecoder().decode(SessionRuntimeReport.self, from: data)
        #expect(last.heldOutputUsages == [])
        let releases = ServiceLifecycleCoordinator.releases(for: last.usagesToRelease(reportURL: folder.report))
        #expect(releases.map(\.keyCode) == [0])
        #expect(releases.allSatisfy { !$0.isDown })
    }

    /// The rest of the record is sound, but one key in it can't exist.
    @Test @MainActor func aDamagedLedgerStillReleasesShift() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        let last = report(held: [225], ledger: ledger)
        try SessionReportWriter.replaceFile(at: folder.report)(last)
        // Caps Lock (57) is never posted, so it can't be held either.
        for damaged: UInt32 in [.max, 0, 57, 256] {
            ledger.publish([4, damaged])
            #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [225])
            let releases = ServiceLifecycleCoordinator.releases(for: last.usagesToRelease(reportURL: folder.report))
            #expect(releases.first?.keyCode == 56)
        }
    }

    @Test func aReplacedLedgerIsNotTrusted() throws {
        let folder = try Folder()
        let ledger = try SessionHeldKeyLedger(creating: folder.ledger)
        try ledger.file.keep()
        let empty = try Data(contentsOf: folder.ledger)
        try FileManager.default.moveItem(at: folder.ledger, to: folder.url.appendingPathComponent("moved"))
        #expect(throws: POSIXError.self) { try ledger.file.keep() }
        // A valid record with no keys, at the original path.
        try empty.write(to: folder.ledger)
        ledger.publish([225])
        #expect(throws: POSIXError.self) { try ledger.file.keep() }
        let last = report(held: [9], ledger: ledger)
        #expect(last.usagesToRelease(reportURL: folder.report) == [[9]] + (224 ... 231).map { [$0] })
        try SessionReportWriter.replaceFile(at: folder.report)(last)
        #expect(SessionRuntimeReport.read(from: folder.report)?.heldOutputUsages == [9])
    }

    /// Only A was held. Its release must not look like Command-Shift-A.
    @Test @MainActor func precautionaryReleasesDoNotMarkOtherKeysWithModifiers() throws {
        let folder = try Folder()
        let releases = ServiceLifecycleCoordinator.releases(
            for: report(held: [4]).usagesToRelease(reportURL: folder.report)
        )
        #expect(releases.count == 9)
        #expect(releases.first?.keyCode == 0)
        let modifiers = CGEventFlags([.maskShift, .maskControl, .maskAlternate, .maskCommand]).rawValue
        #expect(releases.allSatisfy { !$0.isDown && $0.flags & modifiers == 0 })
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
