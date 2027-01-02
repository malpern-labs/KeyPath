import Foundation
@preconcurrency import XCTest

final class MapperViewModelStructureLintTests: XCTestCase {
    func testMapperSelectionLogicLivesInDedicatedExtension() throws {
        let file = LintScanner.path("Sources/KeyPathAppKit/UI/Mapper/MapperViewModel+Selection.swift")
        let contents = try String(contentsOf: file, encoding: .utf8)

        for requiredText in [
            "extension MapperViewModel",
            "func setInputFromKeyClick(",
            "func loadBehaviorFromExistingRule(",
            "func applyShiftedOutputPreset(",
        ] {
            XCTAssertTrue(contents.contains(requiredText), "Selection extension missing: \(requiredText)")
        }
    }

    func testMapperBaseFileDoesNotRegainSelectionMethods() throws {
        try LintScanner.assertNone(
            [#"func\s+(setInputFromKeyClick|loadBehaviorFromExistingRule|applyShiftedOutputPreset)\("#],
            in: ["Sources/KeyPathAppKit/UI/Mapper/MapperViewModel.swift"],
            planted: ["    func setInputFromKeyClick(keyCode: UInt16) {"],
            "Keep selection and preset logic in MapperViewModel+Selection.swift."
        )
    }
}
