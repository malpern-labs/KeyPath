@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class HrmObservabilityServiceTests: XCTestCase {
    func testTypedActivationReasonsFeedTraceWhenRecognized() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)
        let observedAt = Date()

        center.post(KanataHoldActivation(
            key: "F", action: "lsft", timestamp: 10,
            sessionID: 1, observedAt: observedAt, reason: "opposite-hand"
        ))
        center.post(KanataTapActivation(
            key: "j", action: "j", timestamp: 20,
            sessionID: 1, observedAt: observedAt, reason: "release-before-timeout"
        ))
        center.post(KanataTapActivation(
            key: "k", action: "k", timestamp: 30,
            sessionID: 1, observedAt: observedAt, reason: "unknown-future-reason"
        ))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.recentTraceEvents.map(\.key), ["f", "j"])
        XCTAssertEqual(service.recentTraceEvents.map(\.decision), [.hold, .tap])
        XCTAssertEqual(service.recentTraceEvents.map(\.reason.rawValue), ["opposite-hand", "release-before-timeout"])
    }

    func testCapabilitiesNotificationMarksSupported() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["reload", "hrm-stats", "hrm-trace"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .supported)
        XCTAssertTrue(service.supportsHrmStats)
        XCTAssertTrue(service.supportsHrmTrace)
    }

    func testTraceOnlyCapabilitiesDoNotMarkStatsSupported() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["reload", "hrm-trace"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .traceOnly)
        XCTAssertEqual(service.availability.displayName, "Trace only")
        XCTAssertFalse(service.supportsHrmStats)
        XCTAssertTrue(service.supportsHrmTrace)
    }

    func testTraceEventWithoutStatsCapabilityKeepsTraceOnlyAvailability() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataHrmTraceEvent(key: "f", decision: .hold, reason: .oppositeHand))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .traceOnly)
        XCTAssertFalse(service.supportsHrmStats)
        XCTAssertEqual(service.recentTraceEvents.count, 1)
    }

    func testTraceEventWithStickyStatsCapabilityUpgradesTraceOnlyAvailability() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)
        service._testSetAvailability(.traceOnly)
        service._testSetAdvertisedCapabilities(["hrm-trace", "hrm-stats"])

        center.post(KanataHrmTraceEvent(key: "f", decision: .hold, reason: .oppositeHand))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .supported)
        XCTAssertTrue(service.supportsHrmStats)
        XCTAssertEqual(service.recentTraceEvents.count, 1)
    }

    func testTraceOnlyCapabilitiesUpgradeWhenStatsCapabilityArrives() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace"]))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(service.availability, .traceOnly)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace", "hrm-stats"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .supported)
        XCTAssertTrue(service.supportsHrmStats)
        XCTAssertTrue(service.supportsHrmTrace)
    }

    func testTraceOnlyCapabilitiesDoNotDowngradeStatsSupport() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace", "hrm-stats"]))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(service.availability, .supported)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .supported)
        XCTAssertTrue(service.supportsHrmStats)
        XCTAssertTrue(service.supportsHrmTrace)
    }

    func testTraceOnlyCapabilitiesDoNotOverwriteRuntimeDisabledState() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace", "hrm-stats"]))
        await Task.yield()
        await Task.yield()
        service._testSetAvailability(.disabledInRuntimeConfig)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .disabledInRuntimeConfig)
        XCTAssertTrue(service.supportsHrmStats)
        XCTAssertTrue(service.supportsHrmTrace)
    }

    func testNoHrmCapabilitiesDoNotOverwriteRuntimeDisabledState() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)
        service._testSetAvailability(.disabledInRuntimeConfig)

        center.post(KanataCapabilitiesUpdate(capabilities: ["reload"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .disabledInRuntimeConfig)
        XCTAssertFalse(service.supportsHrmStats)
        XCTAssertFalse(service.supportsHrmTrace)
    }

    func testNoHrmCapabilitiesResetStickyStatsSupport() async {
        let center = NotificationCenter()
        let service = HrmObservabilityService.makeTestInstance(notificationCenter: center)

        center.post(KanataCapabilitiesUpdate(capabilities: ["hrm-trace", "hrm-stats"]))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(service.availability, .supported)
        XCTAssertTrue(service.supportsHrmStats)

        center.post(KanataCapabilitiesUpdate(capabilities: ["reload"]))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(service.availability, .unsupported)
        XCTAssertFalse(service.supportsHrmStats)
        XCTAssertFalse(service.supportsHrmTrace)
    }

    func testFrequentEarlyReleasesAndTimeoutsRemainObservedCounts() {
        let service = HrmObservabilityService.makeTestInstance()
        service._testSetLatestStats(.init(decisionsTotal: 40, tapCount: 28, holdCount: 12,
                                          reasonCounts: .init(releaseBeforeTimeout: 20, oppositeHand: 8, timeout: 12)))
        XCTAssertEqual(service.topReasons.map(\.reason), [.releaseBeforeTimeout, .timeout, .oppositeHand])
        XCTAssertEqual(service.topReasons.map(\.count), [20, 12, 8])
    }

    func testRollAndTimeoutReasonsDoNotOverrideActualTapAndHoldDecisions() throws {
        let service = HrmObservabilityService.makeTestInstance()
        service._testSetRecentTraceEvents([
            .init(schemaVersion: 1, key: "f", decision: .tap, reason: .sameHandRoll, decideLatencyMs: nil),
            .init(schemaVersion: 1, key: "f", decision: .tap, reason: .timeout, decideLatencyMs: 160),
            .init(schemaVersion: 1, key: "f", decision: .hold, reason: .timeout, decideLatencyMs: 200),
            .init(schemaVersion: 1, key: "j", decision: .tap, reason: .releaseBeforeTimeout, decideLatencyMs: nil)
        ])
        let f = try XCTUnwrap(service.perKeyBreakdown.first { $0.key == "f" })
        XCTAssertEqual(f.tapCount, 2)
        XCTAssertEqual(f.holdCount, 1)
        XCTAssertEqual(f.avgLatencyMs, 180)
        let j = try XCTUnwrap(service.perKeyBreakdown.first { $0.key == "j" })
        XCTAssertNil(j.avgLatencyMs)
    }
}
