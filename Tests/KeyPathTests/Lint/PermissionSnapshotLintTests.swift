import Foundation
@preconcurrency import XCTest

/// `PermissionOracle` decides permissions, and everything else asks `SystemStateProvider`, so that
/// one place owns reading what macOS says.
final class PermissionSnapshotLintTests: XCTestCase {
    func testProductionPermissionSnapshotReadsDelegateToSystemStateProvider() throws {
        try LintScanner.assertNone(
            [#"PermissionOracle\.shared\b"#], in: ["Sources"],
            except: ["Sources/KeyPathPermissions/SystemStateProvider+Permissions.swift"],
            planted: ["let snapshot = await PermissionOracle.shared.currentSnapshot()"],
            "Ask SystemStateProvider."
        )
    }
}
