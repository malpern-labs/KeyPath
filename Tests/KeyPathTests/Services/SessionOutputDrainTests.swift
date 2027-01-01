@testable import KeyPathAppKit
import KeyPathCore
import XCTest

final class SessionOutputDrainTests: XCTestCase {
    @MainActor
    func testCaptureLossDuringPublicationReleasesOnlyAlreadyPostedKeys() throws {
        for media in [false, true] {
            var owned = SessionOutputState()
            let previous = try owned.translate(.init(value: 1, usagePage: 7, usage: 4))
            _ = try owned.translateMedia(.init(value: 1, usagePage: SessionKeyMap.consumerPage, usage: 0xE9))
            var next = owned
            if media {
                _ = try next.translateMedia(.init(value: 1, usagePage: SessionKeyMap.consumerPage, usage: 0xEA))
            } else {
                _ = try next.translate(.init(value: 1, usagePage: 7, usage: 5))
            }

            var active = true
            var releases: [UInt16] = []
            var mediaReleases: [UInt32] = []
            let delivered = SessionRuntimeWorker.deliverOutput(next, isDown: true, publish: { ledger in
                XCTAssertEqual(ledger.heldUsages, next.heldUsages)
                XCTAssertEqual(ledger.heldMediaUsages, next.heldMediaUsages)
                active = false
            }, postIfCurrent: {
                guard !active else { return true }
                // The real session check finishes the worker here, before any post.
                SessionRuntimeWorker.releaseOwnedOutputs(&owned, post: {
                    releases.append($0.keyCode)
                    return true
                }, postMedia: {
                    mediaReleases.append($0.usage)
                    return true
                })
                return false
            }, didPost: { owned = $0 })
            XCTAssertFalse(delivered)
            XCTAssertEqual(releases, [previous.keyCode])
            XCTAssertEqual(mediaReleases, [0xE9])
            XCTAssertTrue(owned.heldUsages.isEmpty)
            XCTAssertTrue(owned.heldMediaUsages.isEmpty)
        }
    }

    @MainActor
    func testPressPublishedBeforePostingAndReleaseOnlyAfterSuccess() throws {
        var owned = SessionOutputState()
        var trace: [String] = []
        func deliver(value: UInt64, success: Bool) throws {
            var next = owned
            let output = try next.translate(.init(value: value, usagePage: 7, usage: 4))
            let delivered = SessionRuntimeWorker.deliverOutput(
                next, isDown: output.isDown, isRepeat: output.isRepeat, publish: { ledger in
                    trace.append(ledger.heldUsages.isEmpty ? "clear" : "publish")
                }, postIfCurrent: {
                    trace.append("post")
                    return success
                }, didPost: {
                    owned = $0
                    trace.append("commit")
                }
            )
            XCTAssertEqual(delivered, success)
        }
        try deliver(value: 1, success: false)
        XCTAssertEqual(trace, ["publish", "post"])
        XCTAssertTrue(owned.heldUsages.isEmpty)
        trace = []
        try deliver(value: 1, success: true)
        try deliver(value: 2, success: true)
        try deliver(value: 0, success: false)
        XCTAssertEqual(trace, ["publish", "post", "commit", "post", "commit", "post"])
        XCTAssertEqual(owned.heldUsages, [4])
        trace = []
        try deliver(value: 0, success: true)
        XCTAssertEqual(trace, ["post", "commit", "clear"])
        XCTAssertTrue(owned.heldUsages.isEmpty)
    }

    @MainActor
    func testSlowOutputCannotLetNativeInputOvertakeAvailableLettersOrShift() {
        for burst: [UInt32] in [[4, 5], [4, 225, 5]] {
            var events = burst
            var posted: [UInt32] = []
            var now: UInt64 = 0
            let latency = SessionWorkerLatency(now: { now })
            var state = SessionOutputState()
            SessionOutputDrain.run(receive: {
                guard !events.isEmpty else { return .success(nil) }
                return .success(.init(value: 1, usagePage: 7, usage: events.removeFirst()))
            }) { result in
                guard case let .success(event?) = result else { return false }
                return latency.measure(.post) {
                    guard (try? state.translate(event)) != nil else { return false }
                    posted.append(event.usage)
                    now += 300_000_000
                    return true
                }
            }
            // A native key can pass straight through the next tap callback.
            posted.append(6)
            XCTAssertEqual(posted, burst + [6])
            let native = SessionRuntimeWorker.inputPassthroughFlags(
                original: [], modifiers: state.modifierFlags, preserveEventMetadata: false
            )
            XCTAssertEqual(native.rawValue, burst.contains(225) ? SessionKeyMap.modifierFlags(for: 225) : 0)
        }
    }

    func testDrainReturnsOnEmptyReadOrOriginalCountLimit() {
        for size in [0, 2, 64] {
            var reads = 0
            SessionOutputDrain.run(receive: {
                reads += 1
                return reads <= size ? .success(.init(value: 1, usagePage: 7, usage: 4)) : .success(nil)
            }) { result in
                guard case .success(_?) = result else { return false }
                return true
            }
            XCTAssertEqual(reads, min(size + 1, SessionOutputDrain.batchSize))
        }
    }

    @MainActor
    func testTapLossSeparatesWorkerCheckAndReportFromActiveTick() {
        var now: UInt64 = 0
        let latency = SessionWorkerLatency(now: { now })
        latency.begin(.tick)
        XCTAssertTrue(latency.measure(.outputCheck) { now += 311_000_000; return true })
        latency.begin(.report)
        now += 25_000_000
        latency.end(.report)
        XCTAssertFalse(latency.measure(.outputCheck) { now += 2_000_000; return false })
        let diagnostic = latency.summary()
        XCTAssertTrue(diagnostic.contains("tick=0/0/338"))
        XCTAssertTrue(diagnostic.contains("outputCheck=2/311/-"))
        XCTAssertTrue(diagnostic.contains("report=25/25/-"))
        XCTAssertTrue(diagnostic.contains("inputCheck=0/0/-"))
        latency.end(.tick)
        XCTAssertTrue(latency.summary().contains("tick=338/338/-"))
    }

    @MainActor
    func testTapLossAttributesTotalCostAcrossOutputsAndRetainsPreviousBusyTick() {
        var now: UInt64 = 0
        let latency = SessionWorkerLatency(now: { now })
        latency.begin(.tick)
        for _ in 0 ..< 6 {
            for _ in 0 ..< 2 {
                _ = latency.measure(.outputCheck) { now += 70_500_000; return true }
            }
            _ = latency.measure(.report) { now += 20_000_000; return true }
            _ = latency.measure(.post) { now += 10_000_000; return true }
        }
        let totals = "ms=1026 checks=12/846 reports=6/120 posts=6/60"
        XCTAssertTrue(latency.summary().contains("currentTick " + totals))
        latency.end(.tick)
        latency.begin(.tick)
        now += 1_000_000
        latency.end(.tick)
        latency.begin(.tick)
        _ = latency.measure(.outputCheck) { now += 3_000_000; return true }
        let result = latency.summary()
        XCTAssertTrue(result.contains("previousBusyTick " + totals))
        XCTAssertTrue(result.contains("currentTick ms=3 checks=1/3 reports=0/0 posts=0/0"))
    }

    func testExactLimitCanDrainAndResetButAnExtraEventStops() {
        var drain = SessionOutputDrain()
        let press = KanataHostBridgePassthruOutputEvent(value: 1, usagePage: 7, usage: 4)
        for _ in 0 ..< 2 {
            for _ in 0 ..< 256 {
                XCTAssertEqual(drain.admit(press), .forward)
            }
            XCTAssertEqual(drain.consecutive, 256)
            drain.observedEmpty()
        }
        for _ in 0 ..< SessionOutputDrain.burstLimit {
            XCTAssertEqual(drain.admit(press), .forward)
        }
        XCTAssertEqual(drain.admit(press), .stop)
    }

    func testBothDeleteDirectionsAndHardwareRepeatsShareOneBacklogLimit() {
        var drain = SessionOutputDrain()
        for usage: UInt32 in [42, 76] {
            XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: usage)), .forward)
            XCTAssertEqual(drain.admit(.init(value: 2, usagePage: 7, usage: usage)), .forward)
            XCTAssertEqual(drain.admit(.init(value: 0, usagePage: 7, usage: usage)), .forward)
        }
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 12, usage: 42)), .forward)
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 42)), .stop)
        drain.observedEmpty()
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 76)), .forward)
    }

    func testQueuedManagedDeleteDoesNotRetireWorkerBeforeFollowingLetter() throws {
        for usage: UInt32 in [42, 76] {
            var drain = SessionOutputDrain()
            var outputs = SessionOutputState()
            let down = KanataHostBridgePassthruOutputEvent(value: 1, usagePage: 7, usage: usage)
            let up = KanataHostBridgePassthruOutputEvent(value: 0, usagePage: 7, usage: usage)
            // Delete was already down. The next drain starts with its release.
            _ = try outputs.translate(down)
            var presses: [UInt32] = []
            let burst = Array(repeating: [up, down], count: 6).flatMap { $0 }
            for event in burst + [up, .init(value: 1, usagePage: 7, usage: 4), .init(value: 0, usagePage: 7, usage: 4)] {
                switch drain.admit(event) {
                case .forward: break
                case .suppress: continue
                case .stop: return XCTFail("Worker stopped after \(drain.summary), before A")
                }
                if try outputs.translate(event).isDown { presses.append(event.usage) }
            }
            XCTAssertEqual(presses, [usage, usage, usage, usage, 4])
            XCTAssertTrue(outputs.heldUsages.isEmpty)
        }
    }

    /// The app can send a macro while the worker looks for output less often.
    func testAMacroThatArrivesDuringASlowTickLosesNoErase() {
        var drain = SessionOutputDrain()
        func send(_ usages: [UInt32]) -> [SessionOutputDrain.Decision] {
            usages.flatMap { usage in
                [UInt64(1), 0].map { drain.admit(.init(value: $0, usagePage: 7, usage: usage)) }
            }
        }
        drain.allowForSlowTick()
        XCTAssertEqual(Set(send(Array(repeating: 42, count: 6))), [.forward])
        drain.observedEmpty()
        drain.allowForSlowTick()
        XCTAssertEqual(Set(send([42, 80, 42, 80, 42, 80, 42, 80, 42, 80, 42])), [.forward], "Arrows between erases")

        // Runaway erasing is still cut short, and the usual limit returns once caught up.
        XCTAssertTrue(send(Array(repeating: 42, count: 2 * SessionOutputDrain.slowTickErases)).contains { $0 != .forward })
        drain.observedEmpty()
        XCTAssertEqual(send(Array(repeating: 42, count: 5)).filter { $0 == .forward }.count, 2 * SessionOutputDrain.eraseLimit)
    }

    func testSuppressedReleaseCrossesEmptyReadWithoutSwallowingNextPress() {
        var drain = SessionOutputDrain()
        let down = KanataHostBridgePassthruOutputEvent(value: 1, usagePage: 7, usage: 42)
        let up = KanataHostBridgePassthruOutputEvent(value: 0, usagePage: 7, usage: 42)
        for _ in 0 ..< SessionOutputDrain.eraseLimit {
            XCTAssertEqual(drain.admit(down), .forward)
            XCTAssertEqual(drain.admit(up), .forward)
        }
        XCTAssertEqual(drain.admit(down), .suppress)
        drain.observedEmpty()
        XCTAssertEqual(drain.admit(.init(value: 0, usagePage: 7, usage: 76)), .forward)
        XCTAssertEqual(drain.admit(up), .suppress)
        XCTAssertEqual(drain.admit(down), .forward)
        XCTAssertEqual(drain.admit(up), .forward)
    }

    func testSuppressedRepeatsStillCountTowardRunawayLimit() {
        var drain = SessionOutputDrain()
        for index in 0 ..< SessionOutputDrain.burstLimit {
            let event = KanataHostBridgePassthruOutputEvent(value: index.isMultiple(of: 2) ? 1 : 0, usagePage: 7, usage: 76)
            XCTAssertEqual(drain.admit(event), index < 8 ? .forward : .suppress)
        }
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 76)), .stop)
        XCTAssertFalse(drain.eraseBlocked)
        drain.observedEmpty()
        XCTAssertEqual(drain.largeOutputBursts, 1)
    }

    func testInterruptingTheRunPreservesTheBacklogStop() {
        var drain = SessionOutputDrain()
        for _ in 0 ..< SessionOutputDrain.eraseLimit {
            XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 42)), .forward)
            XCTAssertEqual(drain.admit(.init(value: 0, usagePage: 7, usage: 42)), .forward)
        }
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 4)), .forward)
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 42)), .stop)
        XCTAssertTrue(drain.eraseBlocked)
    }
}
