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
        let patterns = [
            #"\bvar selected(App|SystemAction|URL|Folder|Script|LayerOutput)\b.*="#,
            #"func save(App|System|URL|Folder|Script|Layer)\w*(Mapping|Switch)\w*\("#
        ]
        let allowed = "func saveAppSpecificMapping("
        for folder in ["Mapper", "Overlay"] {
            for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources/KeyPathAppKit/UI/\(folder)")) {
                let lines = try LintScanner.matchingLines(in: file, patterns: patterns).filter { !$0.contains(allowed) }
                XCTAssertEqual(lines, [], "\(file.lastPathComponent): add a ChosenOutput.Kind; saveChosenAction saves it.")
            }
        }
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
