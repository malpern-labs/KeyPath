import Foundation
@preconcurrency import XCTest

/// Prevents reintroducing SnapshotTesting's Core Image-backed NSImage diff,
/// which raises an Objective-C exception under the pinned stable Xcode.
final class AppKitSnapshotStrategyLintTests: XCTestCase {
    func testSnapshotHarnessAvoidsCoreImageBackedImageStrategy() throws {
        try LintScanner.assertNone(
            [#"Snapshotting<NSImage, NSImage>\s*=\s*\.image"#],
            in: ["Tests/KeyPathSnapshotTests/Support/SnapshotHelpers.swift"],
            planted: ["let strategy: Snapshotting<NSImage, NSImage> = .image(precision: 0.99)"],
            "Use appKitPNGStrategy. SnapshotTesting's tolerant `.image` diff crashes in CILabDeltaE on stable Xcode."
        )
    }
}
