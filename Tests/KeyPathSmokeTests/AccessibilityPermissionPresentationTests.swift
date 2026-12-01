import Foundation
import KeyPathCore
import XCTest

final class AccessibilityPermissionPresentationTests: XCTestCase {
    func testUsesTheSystemPaneNameInDisplayedGuidance() {
        let copy = AccessibilityPermissionPresentation(systemPaneName: "System & App Protection Override")
        XCTAssertEqual(copy.name, "System & App Protection Override")
        XCTAssertEqual(copy.openButtonTitle, "Open Settings")
        XCTAssertEqual(copy.enableTitle, "Enable System & App Protection Override")
        XCTAssertEqual(copy.turnOnInstruction, "Turn on KeyPath under System & App Protection Override.")
        XCTAssertEqual(copy.grantInstruction, "Open KeyPath.app and grant System & App Protection Override in System Settings > Privacy & Security > System & App Protection Override")
    }

    func testFallsBackToTheBuiltInNameWithoutASystemName() {
        XCTAssertEqual(AccessibilityPermissionPresentation(systemPaneName: nil).name, "Device Control and Data Access")
    }

    func testLookupReadsTheRequestedLanguageThenEnglish() throws {
        let table = try writeTable([
            "en": ["ACCESSIBILITY": "System & App Protection Override", "ACCESSIBILITY_APPS": "Accessibility"],
            "ja": ["ACCESSIBILITY": "システムとアプリの保護の上書き"],
            "LocProvenance": ["en": "1"],
        ])
        XCTAssertEqual(SystemSettingsPaneName.lookup(key: "ACCESSIBILITY", table: table, preferredLanguages: ["ja"]), "システムとアプリの保護の上書き")
        XCTAssertEqual(SystemSettingsPaneName.lookup(key: "ACCESSIBILITY_APPS", table: table, preferredLanguages: ["ja"]), "Accessibility")
        XCTAssertEqual(SystemSettingsPaneName.lookup(key: "ACCESSIBILITY", table: table, preferredLanguages: ["en-US"]), "System & App Protection Override")
        XCTAssertNil(SystemSettingsPaneName.lookup(key: "MISSING", table: table, preferredLanguages: ["en"]))
    }

    func testLookupReturnsNilForAMissingOrUnreadableTable() throws {
        let dir = try temporaryDirectory()
        XCTAssertNil(SystemSettingsPaneName.lookup(key: "ACCESSIBILITY", table: dir.appendingPathComponent("absent.loctable")))
        let garbage = dir.appendingPathComponent("garbage.loctable")
        try Data("not a plist".utf8).write(to: garbage)
        XCTAssertNil(SystemSettingsPaneName.lookup(key: "ACCESSIBILITY", table: garbage))
    }

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pane-name-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func writeTable(_ contents: [String: [String: String]]) throws -> URL {
        let url = try temporaryDirectory().appendingPathComponent("Localizable.loctable")
        try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: url)
        return url
    }
}
