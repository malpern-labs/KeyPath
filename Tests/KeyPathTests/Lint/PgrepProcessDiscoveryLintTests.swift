import Foundation
@preconcurrency import XCTest

/// Guards W1/W2 process-discovery migration slices.
///
/// `SystemProbeClient` owns `pgrep`. Production consumers should call
/// `SystemStateProvider` for process discovery.
final class PgrepProcessDiscoveryLintTests: XCTestCase {
    func testProductionPgrepDiscoveryIsCentralizedInCoreProvider() throws {
        try LintScanner.assertNone(
            [#"(?i)subprocessRunner(\.shared)?\.pgrep"#, #"/usr/bin/pgrep"#], in: ["Sources"],
            except: ["Sources/KeyPathCore/SystemProbeClient.swift"],
            planted: ["await SubprocessRunner.shared.pgrep(\"kanata\")", "try await runner.run(\"/usr/bin/pgrep\", args: [\"-x\"])"],
            "Ask SystemStateProvider."
        )
    }
}
