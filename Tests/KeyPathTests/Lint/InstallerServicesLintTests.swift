import Foundation
@preconcurrency import XCTest

/// `InstallerServices.current` is the one launch-time global the installer reads
/// (project review O4). It stays main-actor isolated.
final class InstallerServicesLintTests: XCTestCase {
    func testInstallerServicesRemainMainActorIsolated() throws {
        try LintScanner.assertNone(
            [#"nonisolated\s*\(unsafe\)"#], in: ["Sources/KeyPathWizardCore/InstallerServices.swift"],
            planted: ["public nonisolated(unsafe) static var current = InstallerServices()"],
            "InstallerServices is @MainActor; do not get round it."
        )
    }
}
