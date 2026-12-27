import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
@testable import KeyPathPermissions
@testable import KeyPathWizardCore
import Testing

@MainActor
@Suite("SystemValidator Tests")
struct SystemValidatorTests {
    @Test("SystemSnapshot has fresh timestamp")
    func snapshotFreshness() async {
        // The real 12 s deadline is for the app. Here it would only measure how busy the test machine is.
        let validator = SystemValidator(runtimeEvidence: { (false, false) }, captureTimeout: 600)

        let before = Date()
        let snapshot = await validator.checkSystem()

        // Stamped when captured, not before the capture began.
        #expect(snapshot.timestamp >= before)
        #expect(snapshot.captureStatus == .complete)
        #expect(!snapshot.health.kanataRunning)

        // Should not crash on validate()
        snapshot.validate()
    }

    @Test("Cached permission reads still check runtime readiness on every capture")
    func cachedPermissionReadsStillCheckRuntimeReadiness() async {
        let runtime = StoppedRuntimeProbe()
        let validator = SystemValidator(
            runtimeEvidence: { await (runtime.isRunning(), false) },
            captureTimeout: 600
        )

        let first = await validator.checkSystem(freshness: .cached)
        let second = await validator.checkSystem(freshness: .cached)

        #expect(first.captureStatus == .complete)
        #expect(second.captureStatus == .complete)
        #expect(first.id != second.id)
        #expect(await runtime.checkCount == 2)
    }

    @Test("SystemSnapshot validates staleness")
    func snapshotStalenessDetection() {
        // Create a snapshot with old timestamp
        let oldTimestamp = Date(timeIntervalSinceNow: -35)

        let snapshot = SystemSnapshot(
            permissions: PermissionOracle.Snapshot.fixture(accessibility: .unknown, runtimeKeyAccess: .unknown),
            components: ComponentStatus(
                kanataBinaryInstalled: false
            ),
            conflicts: ConflictStatus(conflicts: [], canAutoResolve: false),
            health: HealthStatus(
                kanataRunning: false
            ),
            timestamp: oldTimestamp
        )

        // Age should be > 30 seconds
        #expect(snapshot.age > 30.0)

        // validate() should assert in debug builds
        // (We can't test this directly without crashing the test)
    }

    @Test("Incomplete snapshot is never ready and exposes staleness separately")
    func incompleteSnapshotContract() {
        let context = SystemContextBuilder().build()
        let snapshot = SystemSnapshot(
            permissions: context.permissions,
            components: context.components,
            conflicts: context.conflicts,
            health: context.services,
            timestamp: Date(timeIntervalSinceNow: -5),
            captureStatus: .cancelled
        )

        #expect(!snapshot.isReady)
        #expect(snapshot.captureStatus == .cancelled)
        #expect(snapshot.isStale(maxAge: 1))
    }

    @Test("Canonical capture timeout returns first-class timed-out evidence")
    func canonicalCaptureTimeout() async {
        // Returning at all is the proof: the work below never finishes by itself.
        let snapshot = await SystemValidator.boundedCapture(timeout: 0.01) {
            while !Task.isCancelled {
                await Task.yield()
            }
            return .unavailable(captureStatus: .failed, source: "late-test-result")
        }

        #expect(snapshot.captureStatus == .timedOut)
    }

    @Test("Canonical capture returns completed evidence before its deadline")
    func canonicalCaptureCompletes() async {
        let expected = SystemSnapshot.unavailable(captureStatus: .failed, source: "test-result")
        // Returns at once. The long deadline keeps a busy machine from reaching it.
        let snapshot = await SystemValidator.boundedCapture(timeout: 60) { expected }

        #expect(snapshot.id == expected.id)
        #expect(snapshot.captureStatus == .failed)
    }

    @Test("Cancelling canonical capture returns cancelled evidence")
    func canonicalCaptureCancellation() async {
        let capture = Task { @MainActor in
            await SystemValidator.boundedCapture(timeout: 60) {
                while !Task.isCancelled {
                    await Task.yield()
                }
                return .unavailable(captureStatus: .failed, source: "late-test-result")
            }
        }
        await Task.yield()
        capture.cancel()

        let snapshot = await capture.value
        #expect(snapshot.captureStatus == .cancelled)
    }
}

private actor StoppedRuntimeProbe {
    private(set) var checkCount = 0

    func isRunning() -> Bool {
        checkCount += 1
        return false
    }
}
