import XCTest

/// Simple Key Mappings kept its rules in the generated `keypath.kbd`. The engine refused every one of
/// them, and the next saved rule would have written the file again without it. Save a rule instead.
final class GeneratedFileEditLintTests: XCTestCase {
    func testNothingInTheAppEditsTheGeneratedFile() throws {
        let calls = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"\b(editConfiguration|saveGeneratedConfig)\("#
        ]).filter { !$0.contains("Managers/SaveCoordinator.swift:") }
        XCTAssertEqual(calls, [], "Save a rule, and let KeyPath write the file from it.")
    }
}
