import Foundation
import XCTest

/// Screens and commands read rules through `SavedRules`, or a facade that does. One that loads
/// a file itself can forget what the others count, such as custom rules or rules that are off.
final class SavedRulesReaderLintTests: XCTestCase {
    /// These read the files in order to change them, under the operation that saves the change.
    /// How many lines each may have. Lower the count when one goes.
    private static let editors: [String: Int] = [
        "Sources/KeyPathAppKit/CLI/PacksFacade.swift": 2,
        // App rules, to put them back if clearing the others fails.
        "Sources/KeyPathAppKit/Managers/RuntimeCoordinator+RuleCollections.swift": 1,
        // App rules, which SavedRules does not hold.
        "Sources/KeyPathAppKit/Services/Configuration/AppConfigGenerator+IncludeFile.swift": 1,
        "Sources/KeyPathAppKit/Services/Packs/PackInstaller.swift": 2,
        "Sources/KeyPathAppKit/Services/RuleCollections/RuleCollectionsManager+Bootstrap.swift": 2,
        // App rules and what a pack replaced.
        "Sources/KeyPathAppKit/Services/RuleCollections/RuleCollectionsManager+Layers.swift": 2,
        "Sources/KeyPathAppKit/Services/RuleCollections/RuleCollectionsManager+Mutation.swift": 2
    ]

    /// A second copy of the decoding can give a damaged or missing setting another default.
    func testTheLeaderKeyIsDecodedInOnePlace() throws {
        try LintScanner.assertNone(
            [#"decode\(LeaderKeyPreference\.self"#, #""KeyPath\.LeaderKey\.Preference""#], in: ["Sources"],
            except: ["RecoverableRuleWrite.swift"],
            planted: ["try JSONDecoder().decode(LeaderKeyPreference.self, from: data)", "defaults.data(forKey: \"KeyPath.LeaderKey.Preference\")"],
            "Use LeaderKeyPreference(persistedData:) and PreferenceRole.leader.key."
        )
    }

    func testEveryPartOfTheAppReadsRulesThroughSavedRules() throws {
        let app = try LintScanner.matchingLines(
            under: LintScanner.path("Sources/KeyPathAppKit"), patterns: [
                #"\.(loadCollections|loadCollectionsDetailed|loadCollectionsForEditing|loadRules|loadForMutation|collectionsWithASavedState|listCollections|listRules)\("#
            ]
        )
        let found = Dictionary(grouping: app) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.editors.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.editors[file] ?? 0,
                           "\(file): use SavedRules.load().\n\(found[file]?.joined(separator: "\n") ?? "")")
        }
        try LintScanner.assertNone(
            [#"(RuleCollectionStore|CustomRulesStore)\.shared|\.(loadCollections|loadRules)\(\)"#], in: ["Sources/KeyPathCLI"],
            planted: ["let rules = await CustomRulesStore.shared.loadRules()"],
            "Use SavedRules.load(), or the facade for a command."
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
