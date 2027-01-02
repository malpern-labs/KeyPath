import XCTest

/// The ways a check can pass without checking anything.
final class LintScannerTests: XCTestCase {
    func testACheckThatCouldNotFindAnythingFails() throws {
        let sources = LintScanner.path("Sources")
        XCTAssertThrowsError(try LintScanner.matchingLines(under: sources, patterns: ["NoSuchNameAnywhere"]))
        XCTAssertThrowsError(try LintScanner.swiftFiles(under: LintScanner.path("Sources/KeyPathAppKit/InstallationWizard")), "no fewest number")
        XCTAssertThrowsError(try LintScanner.swiftFiles(under: sources, fewest: 100_000))

        var failures: [String] = []
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { failures.append($0.compactDescription); return true }
        XCTExpectFailure("each check below is broken", options: options) {
            LintScanner.assertNone(["old"], inText: "new", planted: ["new"], "")
            LintScanner.assertNone(["old", "older"], inText: "new", planted: ["old"], "")
            LintScanner.assertNone(["old"], inText: "", planted: ["old"], "")
            LintScanner.assertNone(["old"], inText: "old", planted: ["old"], "Found it")
        }
        for reason in ["does not find: new", "pattern works: older", "No text to read", "Found it"] {
            XCTAssertTrue(failures.contains { $0.contains(reason) }, "\(reason) in \(failures)")
        }
    }
}
