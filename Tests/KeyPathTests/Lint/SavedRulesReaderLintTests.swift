import Foundation
import XCTest

/// Loading saved rules is the compiler's to check: see `RulesToChange`. These keep what goes with it in one place.
final class SavedRulesReaderLintTests: XCTestCase {
    /// A second copy of the decoding can give a damaged or missing setting another default.
    func testTheLeaderKeyIsDecodedInOnePlace() throws {
        try LintScanner.assertNone(
            [#"decode\(LeaderKeyPreference\.self"#, #""KeyPath\.LeaderKey\.Preference""#], in: ["Sources"],
            except: ["RecoverableRuleWrite.swift"],
            planted: ["try JSONDecoder().decode(LeaderKeyPreference.self, from: data)", "defaults.data(forKey: \"KeyPath.LeaderKey.Preference\")"],
            "Use LeaderKeyPreference(persistedData:) and PreferenceRole.leader.key."
        )
    }

    /// `PackPlan` works out what a pack turns on or off, for the preview and the change alike.
    func testPackInstallerDoesNotSwitchRulesItself() throws {
        try LintScanner.assertNone(
            [#"isEnabled(\.toggle\(| = )"#], in: ["Sources/KeyPathAppKit/Services/Packs"],
            planted: ["collections[index].isEnabled = false"],
            "Work it out in PackPlan, then save the result."
        )
    }

    /// A screen can only tell the truth about a change that says whether it was saved. These say nothing, and
    /// neither do the screens that use them.
    func testANewRuleChangeSaysWhetherItWasSaved() throws {
        let silent = try LintScanner.matchingLines(
            under: LintScanner.path("Sources"), patterns: [#"withRuleMutation\(.*failure: \(\)"#]
        )
        XCTAssertEqual(silent.count, 7, "Return whether it was saved, without @discardableResult.\n\(silent.joined(separator: "\n"))")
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
