import XCTest

final class HangLimitLintTests: XCTestCase {
    /// A wait under a second is for something that must not happen. Where the time is what is being tested, say so here.
    func testNoWaitGivesUpOnABusyMac() throws {
        let timed = ["TCPClientRobustnessTests.swift"]
        let short = try LintScanner.matchingLines(
            under: LintScanner.path("Tests"),
            patterns: [
                #"(fulfillment\(of|wait\(for): .*, timeout: ([1-9]|[12][0-9])(\.[0-9]+)?\)"#,
                #"for _ in [01] ?\.\.[.<] ?[0-9_]+ where "#,
            ]
        ).filter { line in !timed.contains { line.contains("/" + $0) } }
        XCTAssertEqual(short, [], "Use hangLimit, or waitUntil")
    }

    /// The Mac can be busy with something else for longer than 10,000 turns take, which tests used to count.
    func testWaitingOutlastsABusyMac() async {
        let ready = ContinuousClock.now + .milliseconds(300)
        let arrived = await waitUntil { ContinuousClock.now > ready }
        XCTAssertTrue(arrived)
    }
}
