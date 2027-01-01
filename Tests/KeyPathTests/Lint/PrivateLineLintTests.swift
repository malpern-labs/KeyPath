import Foundation
import XCTest

/// Changes wait their turn in `ConfigurationOperationGate`. A screen with a line of its own holds a
/// change back before it gets there, so one made later elsewhere goes first. That turned a pack back
/// on after it was switched off. Each line here says what it checks once its change has its turn.
final class PrivateLineLintTests: XCTestCase {
    private static let lines: [String: (count: Int, reason: String)] = [
        "Sources/KeyPathAppKit/Services/SimpleMods/SimpleModsService.swift": (2, "refuses when the file changed while it waited"),
        "Sources/KeyPathAppKit/Services/WindowManagers/WindowManagerMenuService.swift": (1, "asks another app; saves no rules"),
        "Sources/KeyPathAppKit/UI/Gallery/PackEditQueue.swift": (1, "an option is saved only while the pack is still on"),
        "Sources/KeyPathAppKit/UI/Mapper/MapperViewModel.swift": (1, "a removal gives way to a newer save of the same key in the same editor; one made elsewhere meanwhile is removed too"),
        "Sources/KeyPathAppKit/UI/Overlay/LauncherStore.swift": (1, "edits the shortcuts as they are at its turn")
    ]

    func testEveryPrivateLineSaysWhatItChecksAtItsTurn() throws {
        let found = try Dictionary(grouping: LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"await (previous|prior|last|earlier|preceding|predecessor)\w*\??\.(value|result)\b"#, #"waitingFor\w*\.append\("#
        ])) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.lines.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.lines[file]?.count ?? 0,
                           "\(file) makes a change wait in a line of its own. Let ConfigurationOperationGate order it, or say here what it checks at its turn.")
        }
    }
}
