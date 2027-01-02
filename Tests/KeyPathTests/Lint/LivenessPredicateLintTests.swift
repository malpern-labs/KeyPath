import Foundation
@preconcurrency import XCTest

/// Guards Workstream 2's blessed process-liveness predicate.
///
/// `kill(pid, 0)` has privilege-boundary semantics that are easy to get wrong:
/// EPERM means the process exists but cannot be signaled by this process, while
/// ESRCH is the dead-process condition. Keep that logic centralized in
/// `SystemProbeClient` and delegate through `SystemStateProvider` instead of
/// reimplementing the primitive at call sites.
final class LivenessPredicateLintTests: XCTestCase {
    func testKillZeroLivenessProbeIsCentralized() throws {
        try LintScanner.assertNone(
            [#"kill\s*\([^,\n]+,\s*0\s*\)"#], in: ["Sources"], except: ["SystemProbeClient.swift"],
            planted: ["return kill(pid, 0) == 0"],
            "Use SystemStateProvider.isProcessAlive(pid:)."
        )
    }
}
