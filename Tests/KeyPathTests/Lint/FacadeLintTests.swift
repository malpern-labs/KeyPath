import Foundation
@preconcurrency import XCTest

final class FacadeLintTests: XCTestCase {
    func testDirectAXChecksAreLimitedToPermissionOracle() throws {
        try LintScanner.assertNone(
            [#"AXIsProcessTrusted\("#], in: ["Sources"],
            except: ["Sources/KeyPathPermissions/PermissionOracle.swift"],
            planted: ["guard AXIsProcessTrusted() else { return }"],
            "Ask PermissionOracle."
        )
    }
}
