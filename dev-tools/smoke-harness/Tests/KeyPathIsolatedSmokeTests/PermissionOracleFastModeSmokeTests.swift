import Foundation
import KeyPathPermissions
import Testing

@Suite("PermissionOracle Isolated Fast/Test Mode")
struct PermissionOracleFastModeSmokeTests {
    @Test("Snapshot in test mode completes under 1 second")
    @MainActor
    func snapshotIsFastInTestMode() async {
        let oracle = PermissionOracle()

        let start = Date()
        let snapshot = await oracle.currentSnapshot()
        let duration = Date().timeIntervalSince(start)

        #expect(duration < 1.0)
        #expect(snapshot.runtimeKeyAccess.confidence == .low)
        #expect(snapshot.runtimeKeyAccess.source.contains("test"))
    }

    @Test("Cached snapshot has same timestamp on immediate re-read")
    @MainActor
    func snapshotCachingHonorsTTL() async {
        let oracle = PermissionOracle()

        let first = await oracle.currentSnapshot()
        let second = await oracle.currentSnapshot()

        #expect(first.timestamp.timeIntervalSince1970 == second.timestamp.timeIntervalSince1970)
    }

    @Test("forceRefresh returns a fresh snapshot in test mode")
    @MainActor
    func forceRefreshWorksInTestMode() async {
        let oracle = PermissionOracle()
        let cached = await oracle.currentSnapshot()
        let start = Date()
        let snapshot = await oracle.forceRefresh()
        let duration = Date().timeIntervalSince(start)

        #expect(duration < 1.0)
        #expect(snapshot.timestamp > cached.timestamp)
        #expect(snapshot.runtimeKeyAccess.confidence == .low)
        #expect(!snapshot.diagnosticSummary.isEmpty)
    }
}
