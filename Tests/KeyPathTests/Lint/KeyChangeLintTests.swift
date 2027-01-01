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
}
