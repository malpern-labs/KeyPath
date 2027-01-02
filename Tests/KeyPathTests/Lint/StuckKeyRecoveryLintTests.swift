import Foundation
@preconcurrency import XCTest

final class StuckKeyRecoveryLintTests: XCTestCase {
    func testStuckKeyRecoveryDoesNotRestartKanataAutomatically() throws {
        try LintScanner.assertNone(
            [#"\brestartKanata\b"#],
            in: ["Sources/KeyPathAppKit/Services/Monitoring/StuckKeyRecoveryService.swift"],
            planted: ["await manager.restartKanata(reason: reason)"],
            "Noticing a stuck key may collect evidence and tell the person. They start the repair."
        )
    }
}
