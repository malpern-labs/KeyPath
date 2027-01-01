import KeyPathRulesCore
import XCTest

final class KarabinerAppKeymapImportTests: XCTestCase {
    func testMergePreservesDisabledAppMetadataAndShortcutsOnRetry() throws {
        let bundle = UUID().uuidString
        let existing = AppKeymap(
            mapping: AppKeyMapping(
                bundleIdentifier: bundle, displayName: "Custom", virtualKeyName: "vk_custom",
                modifiedAt: .distantPast, isEnabled: false
            ),
            overrides: [
                AppKeyOverride(inputKey: "J", action: .keystroke(key: "down"), description: "My label"),
                AppKeyOverride(inputKey: "k", action: .keystroke(key: "up"))
            ]
        )
        let other = AppKeymap(bundleIdentifier: UUID().uuidString, displayName: "Other")
        let additional = AppKeyOverride(inputKey: "h", action: .keystroke(key: "left"))
        let incoming = AppKeymap(
            bundleIdentifier: bundle, displayName: "Imported",
            overrides: [AppKeyOverride(inputKey: "j", action: .keystroke(key: "down")), additional]
        )
        var current = [existing, other]
        try AppKeymapStore.importKarabinerKeymaps([incoming], into: &current)
        var expected = existing
        expected.overrides.append(additional)
        expected.mapping.modifiedAt = try XCTUnwrap(current.first?.mapping.modifiedAt)
        XCTAssertGreaterThan(expected.mapping.modifiedAt, .distantPast)
        XCTAssertEqual(current, [expected, other])

        try AppKeymapStore.importKarabinerKeymaps([incoming], into: &current)
        XCTAssertEqual(current, [expected, other])
    }

    func testConflictLeavesEntireSelectionUntouched() {
        let bundle = UUID().uuidString
        let existing = AppKeymap(
            bundleIdentifier: bundle, displayName: "Editor",
            overrides: [AppKeyOverride(inputKey: "j", action: .keystroke(key: "down"))]
        )
        let conflict = AppKeymap(
            bundleIdentifier: bundle, displayName: "Imported",
            overrides: [AppKeyOverride(inputKey: "J", action: .keystroke(key: "up"))]
        )
        let newApp = AppKeymap(
            bundleIdentifier: UUID().uuidString, displayName: "Browser", overrides: conflict.overrides
        )
        var current = [existing]
        XCTAssertThrowsError(try AppKeymapStore.importKarabinerKeymaps([newApp, conflict], into: &current)) { error in
            XCTAssertEqual(error as? AppConfigError, .duplicateKeys(duplicates: [
                AppKeymapDuplicate(app: "Editor", keys: ["j"])
            ]))
        }
        XCTAssertEqual(current, [existing])
    }

    func testNewAppUsesUniqueVirtualKeyAndRejectsConflictsInsideImport() throws {
        let existing = AppKeymap(bundleIdentifier: UUID().uuidString, displayName: "Editor")
        var current = [existing]
        var incoming = AppKeymap(
            bundleIdentifier: UUID().uuidString, displayName: "Editor",
            overrides: [
                AppKeyOverride(inputKey: "j", action: .keystroke(key: "down")),
                AppKeyOverride(inputKey: "j", action: .keystroke(key: "up"))
            ]
        )
        XCTAssertThrowsError(try AppKeymapStore.importKarabinerKeymaps([incoming], into: &current))
        XCTAssertEqual(current, [existing])

        incoming.overrides.removeLast()
        try AppKeymapStore.importKarabinerKeymaps([incoming], into: &current)
        let added = try XCTUnwrap(current.last)
        XCTAssertEqual(current.count, 2)
        XCTAssertEqual(added.id, incoming.id)
        XCTAssertEqual(added.overrides, incoming.overrides)
        XCTAssertNotEqual(added.mapping.virtualKeyName, existing.mapping.virtualKeyName)
    }

    func testAnImportedRuleMeetsASavedRuleUnderTheKeysOtherName() throws {
        let bundle = UUID().uuidString
        func app(_ key: String, _ output: String) -> AppKeymap {
            AppKeymap(bundleIdentifier: bundle, displayName: "Editor",
                      overrides: [AppKeyOverride(inputKey: key, action: .keystroke(key: output))])
        }
        let saved = app("enter", "tab")
        var current = [saved]
        try AppKeymapStore.importKarabinerKeymaps([app("ret", "tab")], into: &current)
        XCTAssertEqual(current, [saved], "The same rule again adds nothing")
        XCTAssertThrowsError(try AppKeymapStore.importKarabinerKeymaps([app("ret", "esc")], into: &current))
        XCTAssertEqual(current, [saved])
    }
}
