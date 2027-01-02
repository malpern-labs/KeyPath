import Foundation
@preconcurrency import XCTest

/// The CLI runs as the user and asks the running app for anything that needs the
/// session runtime. It must not grow a privileged execution path.
final class CLIPrivilegeBoundaryLintTests: XCTestCase {
    func testCLIHasNoPrivilegedExecutionPath() throws {
        try LintScanner.assertNone(
            [#"/(launchctl|sudo|osascript)\b"#, #"\bKeyPathConstants\.\w+\.(launchctl|osascript)\b"#],
            in: ["Sources/KeyPathCLI", "Sources/KeyPathCLISupport", "Sources/KeyPathAppKit/CLI"],
            planted: ["process.executableURL = URL(fileURLWithPath: \"/usr/bin/sudo\")", "run(KeyPathConstants.System.launchctl, [\"print\"])"],
            "Ask the running app to do it."
        )
    }
}
