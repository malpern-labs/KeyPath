import Foundation
@preconcurrency import XCTest

/// The session-only bundle has no launcher that users can grant permission to,
/// and KeyPath asks for exactly one permission.
final class SessionPermissionUIContractTests: XCTestCase {
    func testPermissionPageOnlyOffersKeyPathGrantSubject() throws {
        let page = "Sources/KeyPathInstallationWizard/UI/Pages/WizardAccessibilityPage.swift"
        try LintScanner.assertNone(
            ["kanata-launcher", "setServiceBounceNeeded", "Full Disk Access", "inputMonitoring"], in: [page],
            planted: ["Text(\"Drag kanata-launcher here\")", "setServiceBounceNeeded(true)", "Text(\"Full Disk Access\")", "case .inputMonitoring:"],
            "KeyPath asks for Accessibility, for itself."
        )
        let grantActions = try LintScanner.matchingLines(
            in: LintScanner.path(page), patterns: [#"DragToAuthorizeController\.shared\.present"#]
        )
        XCTAssertTrue(grantActions.allSatisfy { $0.contains("subject: .keyPath") })
    }

    func testInputMonitoringPageIsGone() {
        let page = LintScanner.path("Sources/KeyPathInstallationWizard/UI/Pages/WizardInputMonitoringPage.swift")
        XCTAssertFalse(FileManager.default.fileExists(atPath: page.path))
    }

    func testFinderPermissionHelperDoesNotRevealOrModifyRemovedLauncher() throws {
        let helper = "Sources/KeyPathInstallationWizard/UI/Helpers/WizardPermissionFinderHelper.swift"
        let text = try String(contentsOf: LintScanner.path(helper), encoding: .utf8)
        XCTAssertTrue(text.contains("Bundle.main.bundleURL"))
        XCTAssertTrue(text.contains("Bundle.main.bundlePath"))
        try LintScanner.assertNone(
            ["bundledKanataLauncherPath|kanata-launcher", "chflags|setIcon|SubprocessRunner", "ListenEvent"], in: [helper],
            planted: ["reveal(WizardSystemPaths.bundledKanataLauncherPath)", "NSWorkspace.shared.setIcon(icon, forFile: path)", "Privacy_ListenEvent"],
            "Show KeyPath, and change nothing."
        )
    }
}
