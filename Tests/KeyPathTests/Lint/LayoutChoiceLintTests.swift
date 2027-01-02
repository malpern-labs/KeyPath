import Foundation
import XCTest

/// The letter layout was once saved three times and the keyboard shown was written in ten places, so the
/// picker, the labels and the keys could disagree. Each has one saved value, and one owner that writes it.
final class LayoutChoiceLintTests: XCTestCase {
    func testOnlyTheirOwnersWriteTheLayouts() throws {
        let owners: [(what: String, pattern: String, files: Set<String>)] = [
            // The compiler refuses a second caller of `KeymapPreferences.save`. This finds a way around it.
            ("the letter layout's saved names", #""(overlayKeymapId|overlayKeymapIncludePunctuation|activeKeymapId|keymapIncludesPunctuation)""#,
             ["RuleCollectionsManager+Keymap.swift"]),
            // The first writes it, the second reads it for a view. Everyone else uses `LayoutPreferences.shown(in:)`.
            ("the keyboard shown", #"LayoutPreferences\.layoutIdKey"#, ["AutoDetectKeyboardController.swift", "LogicalKeymap.swift"]),
            ("the keyboard shown without one connected", #"baselineLayoutId"#, ["AutoDetectKeyboardController.swift"]),
            ("a view's copy of it", #"AppStorage\((LayoutPreferences|KeymapPreferences)"#, ["LogicalKeymap.swift", "RuleCollectionsManager+Keymap.swift"]),
            // A file is written from the same settings as the rules in it.
            ("the keyboard a file is written for", #"LayoutPreferences\.shown\(in: \.standard"#, ["ContextHUDController+ShowForLayer.swift"]),
            ("its saved name", #""overlayLayoutId""#, ["PhysicalLayoutTypes.swift"])
        ]
        var found = [Set<String>](repeating: [], count: owners.count)
        for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources")) {
            let code = try String(contentsOf: file, encoding: .utf8)
            for (index, owner) in owners.enumerated() where code.range(of: owner.pattern, options: .regularExpression) != nil {
                found[index].insert(file.lastPathComponent)
            }
        }
        for (owner, files) in zip(owners, found) {
            XCTAssertEqual(files, owner.files, "Ask the owner to change \(owner.what).")
        }
    }
}
