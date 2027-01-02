import XCTest

/// An assertion that is always true looks like protection and gives none. About 35 once stood in for tests
/// of the window, its buttons and the emergency stop. A test that only checks for a crash needs no assertion.
final class EmptyAssertionLintTests: XCTestCase {
    func testNoAssertionIsAlwaysTrue() throws {
        try LintScanner.assertNone(
            [
                #"(XCTAssert|XCTAssertTrue|#expect)\((Bool\()?true\b"#, #"XCTAssertFalse\(false\b"#,
                #"== true \|\| \S+ == false"#
            ],
            in: ["Tests"], except: ["EmptyAssertionLintTests.swift"],
            planted: ["XCTAssertTrue(true, \"it works\")", "#expect(Bool(true))", "XCTAssertFalse(false)", "XCTAssert(granted == true || granted == false)"],
            "Check what the code did, or leave the assertion out."
        )
    }
}
