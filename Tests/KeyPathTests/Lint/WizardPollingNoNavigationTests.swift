import Foundation
@preconcurrency import XCTest

/// A wizard page that waits for something may show what it found. Moving to another page is for the
/// person, or for the wizard's own routing once it has looked again.
final class WizardPollingNoNavigationTests: XCTestCase {
    func testPollingMethodsDoNotCallNavigate() throws {
        let polls = try LintScanner.swiftFiles(under: LintScanner.path("Sources/KeyPathInstallationWizard/UI/Pages")).flatMap {
            try Self.polls(in: String(contentsOf: $0, encoding: .utf8))
        }
        XCTAssertEqual(polls.count, 2, "Accessibility and the service page each wait in a loop.")
        for poll in polls {
            LintScanner.assertNone(
                [#"\bnavigateTo\w+\("#], inText: poll,
                planted: ["navigateToNextStep()", "navigationCoordinator.navigateToPage(.summary)"],
                "Show what was found, and do not change the page."
            )
        }
    }

    /// The body of each `while !Task.isCancelled` loop.
    private static func polls(in source: String) -> [Substring] {
        source.matches(of: /while !Task\.isCancelled \{/).map { match in
            var depth = 1
            return source[match.range.upperBound...].prefix { character in
                if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
                return depth > 0
            }
        }
    }
}
