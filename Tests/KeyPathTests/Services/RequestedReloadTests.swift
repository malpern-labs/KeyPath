import Foundation
@testable import KeyPathAppKit
import Testing

@Suite("A requested reload answers the file watcher")
@MainActor
struct RequestedReloadTests {
    private final class Clock { var now = Date(timeIntervalSince1970: 1000) }

    /// What the watcher is told after the command line loaded "a".
    @Test(arguments: [
        (onDisk: "a", later: 0.0, expected: ["loaded", nil] as [String?]),
        (onDisk: "b", later: 0.0, expected: [nil, nil]),
        (onDisk: "a", later: 11.0, expected: [nil, nil]),
        (onDisk: nil, later: 0.0, expected: [nil, nil])
    ] as [(onDisk: String?, later: Double, expected: [String?])])
    func sameBytesAreAnsweredOnceAndOnlyForAWhile(onDisk: String?, later: Double, expected: [String?]) async {
        let clock = Clock()
        let requested = RequestedReload<String>(now: { clock.now })
        let loaded = await requested.run(fingerprint: "a") { "loaded" }
        #expect(loaded == "loaded")
        clock.now += later
        let answers = await [requested.outcome(for: onDisk), requested.outcome(for: onDisk)]
        #expect(answers == expected)
    }

    @Test func theWatcherGetsTheOutcomeOfARequestStillRunning() async {
        let requested = RequestedReload<String>()
        let (started, starting) = AsyncStream<Void>.makeStream()
        let (finish, finishing) = AsyncStream<String>.makeStream()
        let running = Task {
            await requested.run(fingerprint: "a") {
                starting.yield()
                for await outcome in finish {
                    return outcome
                }
                return "stopped"
            }
        }
        for await _ in started {
            break
        }
        let watcher = Task { await requested.outcome(for: "a") }
        await Task.yield()
        finishing.yield("failed")
        #expect(await watcher.value == "failed")
        #expect(await running.value == "failed")
    }

    @Test func aRequestWithNoFileAnswersNothing() async {
        let requested = RequestedReload<String>()
        _ = await requested.run(fingerprint: nil) { "loaded" }
        let answer = await requested.outcome(for: nil)
        #expect(answer == nil)
    }
}
