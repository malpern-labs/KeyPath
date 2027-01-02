import Foundation
@preconcurrency import XCTest

/// KeyPath wraps SwiftPM executables in a signed macOS app. Target resource
/// bundles are packaged in Contents/Resources, while SwiftPM's generated
/// Bundle.module accessor searches the app root and then an absolute build path.
final class PackagedResourceBundleAccessLintTests: XCTestCase {
    func testPackagedLibraryTargetsUseExplicitResourceResolvers() throws {
        try LintScanner.assertNone(
            [#"#bundle\b"#, #"Bundle\.module\b"#],
            in: ["Sources/KeyPathApp", "Sources/KeyPathAppKit", "Sources/KeyPathInstallationWizard"],
            planted: ["Text(\"Hello\", bundle: #bundle)", "let url = Bundle.module.url(forResource: name, withExtension: nil)"],
            "Use KeyPath's own resource resolver. SwiftPM's crashes once the folder it was built in is gone."
        )
    }
}
