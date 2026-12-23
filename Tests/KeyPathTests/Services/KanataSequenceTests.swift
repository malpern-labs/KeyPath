import Foundation
@testable import KeyPathAppKit
@preconcurrency import XCTest

final class KanataSequenceTests: XCTestCase {
    private let now = ContinuousClock.now

    private func frame(
        _ phase: String,
        id: UInt64 = 1,
        prefix: String = "",
        keys: [String] = ["space"],
        remaining: Int = 500
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["SeqState": [
            "sequence_id": id, "prefix": prefix, "next_keys": keys,
            "phase": phase, "remaining_ms": remaining,
        ] as [String: Any]])
    }

    private func update(
        _ phase: String,
        at time: ContinuousClock.Instant,
        stream: inout KanataSequenceStream,
        timeline: inout SequenceHintTimeline,
        keys: [String] = ["space"],
        remaining: Int = 500
    ) throws {
        let data = try frame(phase, keys: keys, remaining: remaining)
        let change = try XCTUnwrap(stream.receive(data, at: time))
        timeline.receive(change, delayMs: 300, now: time)
    }

    func testEntirePathsFinishBeforeAnyWindowIsNeeded() throws {
        for phase in ["Completed", "Cancelled", "TimedOut"] {
            var stream = KanataSequenceStream()
            var timeline = SequenceHintTimeline()
            try update("Started", at: now, stream: &stream, timeline: &timeline)
            XCTAssertNil(timeline.visible)
            try update("Advanced", at: now + .milliseconds(80), stream: &stream, timeline: &timeline, keys: ["n", "p"])
            XCTAssertNil(timeline.visible)
            try update(phase, at: now + .milliseconds(160), stream: &stream, timeline: &timeline, keys: [], remaining: 0)
            XCTAssertNil(timeline.nextUpdate)
            XCTAssertEqual(timeline.layerRevealAt, phase == "Completed" ? now + .milliseconds(460) : nil)
            timeline.advance(to: now + .seconds(1))
            XCTAssertNil(timeline.visible)
        }
    }

    func testPauseAfterLatestKeyOpensOnlyItsChoicesThenRefreshesWithoutDelay() throws {
        var stream = KanataSequenceStream()
        var timeline = SequenceHintTimeline()
        try update("Started", at: now, stream: &stream, timeline: &timeline)
        let second = now + .milliseconds(100)
        try update("Advanced", at: second, stream: &stream, timeline: &timeline, keys: ["n", "p"])
        timeline.advance(to: now + .milliseconds(251))
        XCTAssertNil(timeline.visible)
        timeline.advance(to: second + .milliseconds(250))
        XCTAssertEqual(timeline.visible?.nextKeys, ["n", "p"])

        // Overlap changes can narrow the choices even with an identical prefix.
        let third = second + .milliseconds(270)
        try update("Advanced", at: third, stream: &stream, timeline: &timeline, keys: ["p"])
        XCTAssertEqual(timeline.visible?.nextKeys, ["p"])
        timeline.advance(to: third + .milliseconds(499))
        XCTAssertNotNil(timeline.visible)
        // A dropped terminal packet cannot leave a stale window open.
        timeline.advance(to: third + .milliseconds(500))
        XCTAssertNil(timeline.visible)
        XCTAssertNil(timeline.nextUpdate)
    }

    func testVisibleHintHandsOffToTheDestinationWithoutAnotherWait() throws {
        var stream = KanataSequenceStream()
        var timeline = SequenceHintTimeline()
        try update("Started", at: now, stream: &stream, timeline: &timeline)
        timeline.advance(to: now + .milliseconds(260))
        XCTAssertNotNil(timeline.visible)
        try update("Completed", at: now + .milliseconds(280), stream: &stream, timeline: &timeline, keys: [], remaining: 0)
        XCTAssertNil(timeline.visible)
        XCTAssertNil(timeline.layerRevealAt)
    }

    func testShortTimeoutAndLateDelivery() throws {
        var stream = KanataSequenceStream()
        var timeline = SequenceHintTimeline()
        try update("Started", at: now, stream: &stream, timeline: &timeline, remaining: 300)
        XCTAssertEqual(timeline.nextUpdate, now + .milliseconds(150))
        timeline.advance(to: now + .milliseconds(300))
        XCTAssertNil(timeline.visible)
        XCTAssertNil(timeline.nextUpdate)
        let change = try XCTUnwrap(stream.receive(frame("Advanced"), at: now))
        timeline.receive(change, delayMs: 200, now: now + .seconds(1))
        XCTAssertNil(timeline.visible)
        XCTAssertNil(timeline.nextUpdate)
    }

    func testResetAndOutOfOrderTailCannotReopenOrDismissAnotherPath() throws {
        var stream = KanataSequenceStream()
        let first = try frame("Started")
        let next = try frame("Advanced", prefix: "g", keys: ["n", "p"])
        XCTAssertNil(stream.receive(next))
        XCTAssertNotNil(stream.receive(first)?.hint)
        XCTAssertEqual(stream.receive(next)?.hint?.prefix, "g")
        XCTAssertEqual(stream.reset(), .cleared)
        XCTAssertNil(stream.receive(next))
        XCTAssertNil(stream.reset())
        XCTAssertNotNil(try stream.receive(frame("Started", id: 2))?.hint)
        XCTAssertNil(try stream.receive(frame("Completed", id: 1)))
        XCTAssertNotNil(try stream.receive(frame("Advanced", id: 2))?.hint)
        XCTAssertEqual(try stream.receive(frame("Cancelled", id: 2)), .cleared)
    }

    func testMalformedProgressClearsHintsAndCannotDriveActions() throws {
        var stream = KanataSequenceStream()
        let invalid = try [
            frame("Unknown"), frame("Advanced", id: 0), frame("Advanced", remaining: -1),
            frame("Advanced", remaining: 0), frame("Advanced", remaining: 65536),
            frame("Advanced", prefix: "bad\nname"), frame("Advanced", keys: [""]),
            frame("Advanced", keys: ["g n"]),
            Data(#"{"SeqState":{"sequence_id":true,"prefix":"k","next_keys":["x"],"phase":"Advanced","remaining_ms":30}}"#.utf8),
            Data(#"{"SeqState":null}"#.utf8),
        ]
        for data in invalid {
            XCTAssertNotNil(try stream.receive(frame("Started"))?.hint)
            XCTAssertEqual(stream.receive(data), .cleared)
            XCTAssertNil(try stream.receive(frame("Advanced")))
        }
    }

    func testReleaseOnlyBranchHidesTheListWithoutRepeatingTheDelay() throws {
        var stream = KanataSequenceStream()
        var timeline = SequenceHintTimeline()
        try update("Started", at: now, stream: &stream, timeline: &timeline)
        timeline.advance(to: now + .milliseconds(260))
        XCTAssertNotNil(timeline.visible)
        try update("Advanced", at: now + .milliseconds(270), stream: &stream, timeline: &timeline, keys: [])
        XCTAssertNil(timeline.visible)
        try update("Advanced", at: now + .milliseconds(300), stream: &stream, timeline: &timeline, keys: ["S-a"])
        XCTAssertEqual(timeline.visible?.nextKeys, ["S-a"])
    }

    func testFastReleaseOnlyBranchKeepsTheDestinationListDeferred() throws {
        var stream = KanataSequenceStream()
        var timeline = SequenceHintTimeline()
        try update("Started", at: now, stream: &stream, timeline: &timeline)
        try update("Advanced", at: now + .milliseconds(50), stream: &stream, timeline: &timeline, keys: [])
        XCTAssertNil(timeline.visible)
        try update("Completed", at: now + .milliseconds(90), stream: &stream, timeline: &timeline, keys: [], remaining: 0)
        XCTAssertEqual(timeline.layerRevealAt, now + .milliseconds(390))
        XCTAssertNil(timeline.nextUpdate)
    }
}
