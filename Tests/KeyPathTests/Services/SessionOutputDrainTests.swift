@testable import KeyPathAppKit
import KeyPathCore
import XCTest

final class SessionOutputDrainTests: XCTestCase {
    func testExactLimitCanDrainAndResetButAnExtraEventStops() {
        var drain = SessionOutputDrain()
        let press = KanataHostBridgePassthruOutputEvent(value: 1, usagePage: 7, usage: 4)
        for _ in 0 ..< 2 {
            for _ in 0 ..< 256 {
                XCTAssertTrue(drain.admit(press))
            }
            XCTAssertEqual(drain.consecutive, 256)
            drain.observedEmpty()
        }
        for _ in 0 ..< SessionOutputDrain.burstLimit {
            XCTAssertTrue(drain.admit(press))
        }
        XCTAssertFalse(drain.admit(press))
    }

    func testBothDeleteDirectionsAndHardwareRepeatsShareOneBacklogLimit() {
        var drain = SessionOutputDrain()
        for usage: UInt32 in [42, 76] {
            XCTAssertTrue(drain.admit(.init(value: 1, usagePage: 7, usage: usage)))
            XCTAssertTrue(drain.admit(.init(value: 2, usagePage: 7, usage: usage)))
            XCTAssertTrue(drain.admit(.init(value: 0, usagePage: 7, usage: usage)))
        }
        XCTAssertTrue(drain.admit(.init(value: 1, usagePage: 12, usage: 42)))
        XCTAssertFalse(drain.admit(.init(value: 1, usagePage: 7, usage: 42)))
        drain.observedEmpty()
        XCTAssertTrue(drain.admit(.init(value: 1, usagePage: 7, usage: 76)))
    }
}
