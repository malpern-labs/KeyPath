import XCTest

/// `openPreferencesTab` opens Settings at a tab. A copy that only posts the message does nothing while Settings is
/// closed, and one that only opens the window shows whichever tab was last used. Two copies did one or the other.
/// A message posted through a variable is not seen.
final class SettingsNavigationLintTests: XCTestCase {
    func testSettingsIsOpenedInOnePlace() throws {
        let sources = LintScanner.path("Sources")
        let opens = try LintScanner.matchingLines(under: sources, patterns: [#"show(Settings|Preferences)Window:"#])
        XCTAssertEqual(opens.map { $0.prefix { $0 != ":" } }, ["Sources/KeyPathAppKit/App.swift"], "Use openPreferencesTab.")
        let posts = try LintScanner.matchingLines(
            under: sources, patterns: [#"\bname: (Notification\.Name)?\.(openSettings\w*|openCapsWord)\b"#],
            // Settings passes the request on to the Rules tab it has just shown.
            allowFileNames: ["SettingsContainerView.swift"]
        )
        XCTAssertEqual(posts, [], "Use openPreferencesTab.")
    }
}
