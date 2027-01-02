import Foundation
@preconcurrency import XCTest

/// `RuntimeCoordinator`, `InstallerEngine` and `SystemValidator` look at the real Mac. `KeyPathTestCase`
/// gives them a stand-in, so a suite that makes one starts from it, or from `KeyPathAsyncTestCase`.
final class TestSeamLintTests: XCTestCase {
    func testCoordinatorSuitesUseKeyPathTestCase() throws {
        XCTAssertTrue(Self.looksAtTheRealMac("final class A: XCTestCase {\n    let engine = InstallerEngine()\n}"))
        XCTAssertFalse(Self.looksAtTheRealMac("final class A: KeyPathTestCase {\n    let engine = InstallerEngine()\n}"))
        let suites = try LintScanner.swiftFiles(under: LintScanner.path("Tests/KeyPathTests"))
            .filter { !$0.path.contains("/Lint/") } // These only name them.
            .filter { try Self.looksAtTheRealMac(String(contentsOf: $0, encoding: .utf8)) }
        XCTAssertEqual(suites.map(\.lastPathComponent), [], "Use KeyPathTestCase or KeyPathAsyncTestCase.")
    }

    private static func looksAtTheRealMac(_ source: String) -> Bool {
        source.contains(": XCTestCase") && !source.contains(": KeyPathTestCase") && !source.contains(": KeyPathAsyncTestCase")
            && source.contains(/\b(RuntimeCoordinator|InstallerEngine|SystemValidator)\s*\(|:\s*(RuntimeCoordinator|InstallerEngine|SystemValidator)\b/)
    }
}
