import Foundation
import XCTest

/// A change made in the Mapper's first view carries everything it saves. Reading the editor's
/// fields there is how an old website, app or hold was once saved with a new key.
final class KeyChangeLintTests: XCTestCase {
    func testTheFirstViewDoesNotUseTheEditor() throws {
        let editor = [
            #"(?<!dualRole\.)\bholdAction\b(?!:)"#,
            #"\b(outputSequence|outputLabel|inputSequence|doubleTapAction|tapDanceSteps|advancedBehavior|shiftedOutput(Label|Sequence)|packAnswer)\b"#,
            #"\bselected(App|SystemAction|URL|Folder|Script|LayerOutput|AppCondition|DeviceCondition)\b"#,
            #"\b(save|save[A-Z]\w*Mapping|makeCustomRule|saveCustomRule|commit)\("#,
        ]
        for file in ["Mapper/KeyChange.swift", "Overlay/OverlayMapperSection+FirstView.swift"] {
            let lines = try LintScanner.matchingLines(in: LintScanner.path("Sources/KeyPathAppKit/UI/\(file)"), patterns: editor)
            XCTAssertEqual(lines, [], "Put what the save needs in KeyChange.")
        }
    }

    /// Each kind of action once had its own field and its own save, and five of the six saves
    /// ignored the app the change was for. An action is one `ChosenOutput`, saved in one place.
    func testAnActionIsOneValueWithOneSave() throws {
        let field = #"\bvar selected(App|SystemAction|URL|Folder|Script|LayerOutput)\b"#
        let save = #"\b(saveCustomRule|saveRemap|commit|saveAppSpecificMapping)\("#
        XCTAssertNotNil("    var selectedURL: String? {".range(of: field, options: .regularExpression))
        XCTAssertNotNil("await manager.saveCustomRule(rule)".range(of: save, options: .regularExpression))

        let saves = ["ChosenOutput.swift", "KeyChange.swift", "MapperViewModel+RuleManagement.swift", "MapperViewModel+AppKeymapIntegration.swift"]
        for folder in ["Mapper", "Overlay"] {
            let root = LintScanner.path("Sources/KeyPathAppKit/UI/\(folder)")
            XCTAssertEqual(
                try LintScanner.matchingLines(under: root, patterns: [field], allowFileNames: ["ChosenOutput.swift"]), [],
                "Add a ChosenOutput.Kind instead of a field."
            )
            XCTAssertEqual(
                try LintScanner.matchingLines(under: root, patterns: [save], allowFileNames: Set(saves)), [],
                "saveChosenAction saves every kind of action."
            )
        }
    }

    /// Setting the app or keyboard alone left the other scope's tap, Hold and Shift on screen, and a recording
    /// still running, to be saved for the wrong one. A view's own save could also read the editor too late.
    func testWhereARuleIsForChangesInOnePlaceAndViewsSaveOneWay() throws {
        let changes = #"\b(selectedAppCondition|selectedDeviceCondition|inputKeyCode|currentLayer) = "#
        let saves = #"\.save\(kanataManager"#
        XCTAssertNotNil("viewModel.selectedAppCondition = condition".range(of: changes, options: .regularExpression))
        XCTAssertNotNil("await viewModel.save(kanataManager: manager)".range(of: saves, options: .regularExpression))
        XCTAssertEqual(
            try LintScanner.matchingLines(
                under: LintScanner.path("Sources/KeyPathAppKit/UI/Overlay"), patterns: [#"viewModel\."# + changes, saves]
            ), [],
            "Use limit(to:), limit(toKeyboard:), setLayer or setInputFromKeyClick, and saveNow()."
        )
    }

    /// `Text(verbatim:)` takes plain text, so a styled `Text` inside it shows as "Text(storage: …".
    func testStyledTextIsNeverPutInsideVerbatimText() throws {
        let files = try LintScanner.swiftFiles(under: LintScanner.path("Sources"))
        XCTAssertGreaterThan(files.count, 100)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: /let (\w+) = Text\(/) {
                let used = source.range(of: #"verbatim: "[^\n]*\\\(\#(match.1)\)"#, options: .regularExpression)
                XCTAssertNil(used, "\(file.lastPathComponent): put \(match.1) beside the other text instead.")
            }
        }
    }
}
