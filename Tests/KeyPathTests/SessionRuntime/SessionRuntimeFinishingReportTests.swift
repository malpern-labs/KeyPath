import Foundation
import KeyPathCore
import Testing

/// A worker's orderly shutdown stops its heartbeat before it releases outputs
/// and restores Caps Lock. The parent must wait for that exit, not stop the
/// worker as hung, or a restart the worker asked for never happens (#1653).
@Suite("Session runtime finishing report")
struct SessionRuntimeFinishingReportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(finishing: Bool?, age: TimeInterval, pid: Int32 = 100) -> SessionRuntimeReport {
        SessionRuntimeReport(
            nonce: "launch-nonce", pid: pid, uid: 501, state: .running,
            accessibility: true, effectiveInputAccess: true, tapActive: false,
            inputCount: 0, outputCount: 0, timestamp: now.addingTimeInterval(-age),
            failure: "managed-caps-profile-changed", finishing: finishing
        )
    }

    @Test func finishingWorkerPastTheHeartbeatWindowIsStillFinishing() {
        let finishing = report(finishing: true, age: 5)
        #expect(!finishing.isCurrent(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
        #expect(finishing.isFinishing(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
    }

    @Test func finishingIsBoundedSoAStuckShutdownStillCountsAsHung() {
        let stuck = report(finishing: true, age: SessionRuntimeReport.finishingGrace + 1)
        #expect(!stuck.isFinishing(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
    }

    @Test func aStaleHeartbeatWithoutTheFlagIsNotFinishing() {
        #expect(!report(finishing: nil, age: 5).isFinishing(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
        #expect(!report(finishing: false, age: 5).isFinishing(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
    }

    @Test func anotherLaunchsReportNeverCounts() {
        let other = report(finishing: true, age: 1, pid: 200)
        #expect(!other.isFinishing(nonce: "launch-nonce", pid: 100, uid: 501, now: now))
        #expect(!report(finishing: true, age: 1).isFinishing(nonce: "other-nonce", pid: 100, uid: 501, now: now))
    }

    @Test func flagSurvivesEncodingAndOldReportsDecodeWithoutIt() throws {
        let decoded = try JSONDecoder().decode(
            SessionRuntimeReport.self, from: JSONEncoder().encode(report(finishing: true, age: 0))
        )
        #expect(decoded.finishing == true)

        let old = try JSONEncoder().encode(report(finishing: nil, age: 0))
        #expect(!String(decoding: old, as: UTF8.self).contains("finishing"))
        #expect(try JSONDecoder().decode(SessionRuntimeReport.self, from: old).finishing == nil)
    }
}
