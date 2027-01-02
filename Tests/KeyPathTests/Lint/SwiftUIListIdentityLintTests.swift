import Foundation
@preconcurrency import XCTest

/// Guards SwiftUI list identities in editable/searchable collections.
///
/// These call sites used collection indices or enumerated offsets as row
/// identity even though rows can be searched, inserted, or removed. That makes
/// SwiftUI reuse the same identity for a different element after mutation,
/// risking focus/state loss and incorrect row animation.
final class SwiftUIListIdentityLintTests: XCTestCase {
    func testQMKSearchRowsUseKeyboardIdentity() throws {
        try LintScanner.assertNone(
            [#"ForEach\(keyboards\.indices,\s*id:\s*\\\.self\)"#],
            in: ["Sources/KeyPathAppKit/UI/Overlay/QMKKeyboardSearchView.swift"],
            planted: [#"ForEach(keyboards.indices, id: \.self) { index in"#],
            "Use KeyboardMetadata.id."
        )
    }

    func testSequenceKeySlotsUseStableSessionIdentity() throws {
        try LintScanner.assertNone(
            [#"ForEach\(sequence\.keys\.wrappedValue\.indices,\s*id:\s*\\\.self\)"#],
            in: ["Sources/KeyPathAppKit/UI/Rules/SequencesModalView.swift"],
            planted: [#"ForEach(sequence.keys.wrappedValue.indices, id: \.self) { index in"#],
            "Use stable session IDs."
        )
    }

    func testChordEditorKeyChipsUseStableSessionIdentity() throws {
        try LintScanner.assertNone(
            [#"ForEach\(Array\(keys\.enumerated\(\)\),\s*id:\s*\\\.offset\)"#],
            in: ["Sources/KeyPathAppKit/UI/Rules/ChordEditorDialog.swift"],
            planted: [#"ForEach(Array(keys.enumerated()), id: \.offset) { index, key in"#],
            "Use stable session IDs."
        )
    }
}
