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
        try LintScanner.assertNone(
            editor,
            in: ["Sources/KeyPathAppKit/UI/Mapper/KeyChange.swift", "Sources/KeyPathAppKit/UI/Overlay/OverlayMapperSection+FirstView.swift"],
            planted: [
                "let hold = viewModel.holdAction",
                "let output = viewModel.outputSequence",
                "let website = viewModel.selectedURL",
                "await viewModel.save(kanataManager: manager)",
            ],
            "Put what the save needs in KeyChange."
        )
    }

    /// Each kind of action once had its own field and its own save, and five of the six saves
    /// ignored the app the change was for. An action is one `ChosenOutput`, saved in one place.
    func testAnActionIsOneValueWithOneSave() throws {
        let field = #"\bvar selected(App|SystemAction|URL|Folder|Script|LayerOutput)\b"#
        let save = #"\b(saveCustomRule|saveRemap|commit|saveAppSpecificMapping)\("#
        let folders = ["Sources/KeyPathAppKit/UI/Mapper", "Sources/KeyPathAppKit/UI/Overlay"]
        try LintScanner.assertNone(
            [field], in: folders, except: ["ChosenOutput.swift"],
            planted: ["    var selectedURL: String? {"], "Add a ChosenOutput.Kind instead of a field."
        )
        try LintScanner.assertNone(
            [save], in: folders,
            except: ["ChosenOutput.swift", "KeyChange.swift", "MapperViewModel+RuleManagement.swift", "MapperViewModel+AppKeymapIntegration.swift"],
            planted: ["await manager.saveCustomRule(rule)"], "saveChosenAction saves every kind of action."
        )
    }

    /// Setting the app or keyboard alone left the other scope's tap, Hold and Shift on screen, and a recording
    /// still running, to be saved for the wrong one. A view's own save could also read the editor too late.
    func testWhereARuleIsForChangesInOnePlaceAndViewsSaveOneWay() throws {
        try LintScanner.assertNone(
            [#"viewModel\.(selectedAppCondition|selectedDeviceCondition|inputKeyCode|currentLayer) = "#, #"\.save\(kanataManager"#],
            in: ["Sources/KeyPathAppKit/UI/Overlay"],
            planted: ["viewModel.selectedAppCondition = condition", "await viewModel.save(kanataManager: manager)"],
            "Use limit(to:), limit(toKeyboard:), setLayer or setInputFromKeyClick, and saveNow()."
        )
    }

    /// `Text(verbatim:)` takes plain text, so a styled `Text` inside it shows as "Text(storage: …".
    func testStyledTextIsNeverPutInsideVerbatimText() throws {
        XCTAssertEqual(Self.styledTextInsideVerbatim("let name = Text(title).bold()\nText(verbatim: \"Use \\(name)\")"), ["name"])
        for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources")) {
            let found = try Self.styledTextInsideVerbatim(String(contentsOf: file, encoding: .utf8))
            XCTAssertEqual(found, [], "\(file.lastPathComponent): put it beside the other text instead.")
        }
    }

    private static func styledTextInsideVerbatim(_ source: String) -> [String] {
        source.matches(of: /let (\w+) = Text\(/).map { String($0.1) }.filter { name in
            source.range(of: #"verbatim: "[^\n]*\\\(\#(name)\)"#, options: .regularExpression) != nil
        }
    }
}
