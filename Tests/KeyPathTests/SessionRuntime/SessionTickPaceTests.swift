@testable import KeyPathAppKit
@preconcurrency import XCTest

final class SessionTickPaceTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    func testStaysFastWhileKeysAreInPlay() {
        var pace = SessionTickPace()
        XCTAssertFalse(pace.noteActivity(now: 10 * second))
        var asked = false
        XCTAssertNil(pace.slowInterval(now: 11 * second - 1, isQuiet: { asked = true; return true }))
        XCTAssertFalse(asked, "The engine is not asked on every fast tick")
        // A pending hold, a sequence or a one-shot can still produce output by itself.
        XCTAssertNil(pace.slowInterval(now: 20 * second, isQuiet: { false }))
        XCTAssertFalse(pace.isSlow)
    }

    func testSlowsDownOnceQuietAndAKeyRestoresThePaceAtOnce() {
        var pace = SessionTickPace()
        _ = pace.noteActivity(now: 10 * second)
        XCTAssertEqual(pace.slowInterval(now: 11 * second, isQuiet: { true }), SessionTickPace.quietInterval)
        XCTAssertTrue(pace.noteActivity(now: 12 * second), "The slow tick already scheduled must be brought forward")
        XCTAssertFalse(pace.noteActivity(now: 12 * second + 1), "Only once")
        XCTAssertNil(pace.slowInterval(now: 12 * second + 2, isQuiet: { true }))
    }

    func testATimedStateThatStartsWhileSlowRestoresThePace() {
        var pace = SessionTickPace()
        XCTAssertNotNil(pace.slowInterval(now: 10 * second, isQuiet: { true }))
        XCTAssertNil(pace.slowInterval(now: 11 * second, isQuiet: { false }))
        XCTAssertFalse(pace.isSlow)
    }
}
