import Foundation
import XCTest

/// The letter layout was once saved three times and the keyboard shown was written in ten places, so the
/// picker, the labels and the keys could disagree. Each has one saved value, and one owner that writes it.
final class LayoutChoiceLintTests: XCTestCase {
    func testOnlyTheirOwnersWriteTheLayouts() throws {
        let owners: [(what: String, pattern: String, files: Set<String>)] = [
            ("the letter layout", #"KeymapPreferences\.save\("#, ["RuleCollectionsManager+Keymap.swift"]),
            ("its saved names", #""(overlayKeymapId|overlayKeymapIncludePunctuation|activeKeymapId|keymapIncludesPunctuation)""#, ["LogicalKeymap.swift"]),
            // The first writes it. The others read it; a file that names the key could write it in a way no pattern sees.
            ("the keyboard shown", #"LayoutPreferences\.layoutIdKey"#, [
                "AutoDetectKeyboardController.swift", "LogicalKeymap.swift", "AppSettings.swift", "ContextHUDController+ShowForLayer.swift",
                "LiveKeyboardOverlayController.swift", "ConfigurationService.swift"
            ]),
            ("the keyboard shown without one connected", #"baselineLayoutId"#, ["AutoDetectKeyboardController.swift"]),
            ("a view's copy of it", #"AppStorage\((LayoutPreferences|KeymapPreferences)"#, ["LogicalKeymap.swift"]),
            ("the keyboard a file is written for", #"UserDefaults\.standard[^\n]*layoutIdKey"#, ["ContextHUDController+ShowForLayer.swift"]),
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
