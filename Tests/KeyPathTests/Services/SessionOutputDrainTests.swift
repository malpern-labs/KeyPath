@testable import KeyPathAppKit
import KeyPathCore
import XCTest

final class SessionOutputDrainTests: XCTestCase {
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
