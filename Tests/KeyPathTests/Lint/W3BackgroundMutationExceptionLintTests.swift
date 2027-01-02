import Foundation
@preconcurrency import XCTest

final class W3BackgroundMutationExceptionLintTests: XCTestCase {
    func testServiceHealthPollingCannotMutateDriverlessRuntime() throws {
        try LintScanner.assertNone(
            [#"\b(turnOff|restartKanata|runSingleAction)\(|\bstop\(for:"#, #"\brun\(intent:\s*\.repair"#],
            in: ["Sources/KeyPathAppKit/Services/MainAppStateController.swift"],
            planted: ["await serviceLifecycle.restartKanata(reason: reason)", "await InstallerEngine().run(intent: .repair)"],
            "Looking at the state must not repair, stop or restart the session."
        )
    }
}
