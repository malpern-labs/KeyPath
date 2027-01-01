import Foundation
import XCTest

/// Screens and commands read rules through `SavedRules`, or a facade that does. One that loads
/// a file itself can forget what the others count, such as custom rules or rules that are off.
final class SavedRulesReaderLintTests: XCTestCase {
    func testScreensAndCommandsDoNotLoadRuleFilesThemselves() throws {
        let screens = try LintScanner.matchingLines(
            under: LintScanner.path("Sources/KeyPathAppKit/UI"), patterns: [
                #"\.(loadCollections|loadCollectionsDetailed|loadCollectionsForEditing|loadRules|loadForMutation|listCollections|listRules)\("#
            ]
        )
        let commands = try LintScanner.matchingLines(
            under: LintScanner.path("Sources/KeyPathCLI"), patterns: [#"(RuleCollectionStore|CustomRulesStore)\.shared|\.(loadCollections|loadRules)\(\)"#]
        )
        XCTAssertEqual(screens + commands, [], "Use SavedRules.load(), or the facade for a command.")
    }

    /// `PackPlan` works out what a pack turns on or off, for the preview and the change alike.
    func testPackInstallerDoesNotSwitchRulesItself() throws {
        let folder = LintScanner.path("Sources/KeyPathAppKit/Services/Packs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("PackInstaller.swift").path))
        let switches = try LintScanner.matchingLines(
            under: folder, patterns: [#"isEnabled(\.toggle\(| = )"#]
        )
        XCTAssertEqual(switches, [], "Work it out in PackPlan, then save the result.")
    }

    /// `settleConflicts` asks about a conflict and turns the other rule off, for every way of
    /// turning something on. Caps Word's both-Shift question is about an option, not a rule.
    func testConflictsAreSettledInOnePlace() throws {
        let asks = try LintScanner.matchingLines(
            under: LintScanner.path("Sources/KeyPathAppKit"), patterns: [#"onConflictResolution(\?\(|!\(| else|\s*\{)|= (self\.)?onConflictResolution"#]
        )
        XCTAssertEqual(asks.filter { $0.contains("+ConflictResolution.swift") }.count, 1, "the check must still find it")
        let others = asks.filter { !$0.contains("+ConflictResolution.swift") }
        XCTAssertEqual(others.count, 1, "Use settleConflicts(of:). Found: \(others)")
    }
}
