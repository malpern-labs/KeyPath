import Foundation
import SwiftParser
import SwiftSyntax
@preconcurrency import XCTest

/// Retire these references with their callers. See docs/architecture/decision-ownership.md.
/// Only the test target uses the parser. It recognizes references, not receiver types.
final class RuleStoreWriteLintTests: XCTestCase {
    private struct Site: Hashable {
        let owner: String
        let function: String
        let method: String
        var direct = true
    }

    private func tokens(_ syntax: some SyntaxProtocol) -> String {
        syntax.tokens(viewMode: .sourceAccurate).map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func recorded(_ owner: String, _ declaration: String, _ method: String) -> Site {
        Site(owner: owner, function: tokens(Parser.parse(source: declaration)), method: method)
    }

    private var legacy: [String: [Site]] {
        let reset = "func resetToDefaultConfig() async throws"
        return [
            "Sources/KeyPathRulesCore/CustomRulesStore.swift": [
                recorded("CustomRulesStore", "func commit(_ edit: RulesFacade.CheckedEdit) throws", "saveRules")
            ],
            "Sources/KeyPathRulesCore/CollectionsFacade.swift": [
                "public func enableCollection(nameOrId: String) async throws -> String?",
                "public func disableCollection(nameOrId: String) async throws -> String?",
                "public func createCollection(name: String, category: String?, summary: String?) async throws -> CLIRuleCollection",
                "public func renameCollection(nameOrId: String, newName: String) async throws -> String?",
                "public func deleteCollection(nameOrId: String) async throws -> Bool",
                "public func duplicateCollection(nameOrId: String, newName: String?) async throws -> CLIRuleCollection?",
                "public func reorderCollection(nameOrId: String, position: Int) async throws -> Bool",
                "public func importCollection(_ exported: CLIExportedCollection, onConflict: CLIConflictStrategy = .fail) async throws -> CLIRuleCollection",
                "public func createLayer(name: String) async throws -> CLIRuleCollection",
                "public func deleteLayer(name: String) async throws -> Int",
                "public func renameLayer(oldName: String, newName: String) async throws -> Int"
            ].map { recorded("CollectionsFacade", $0, "saveCollections") },
            "Sources/KeyPathAppKit/Managers/RuntimeCoordinator.swift": [
                recorded("RuntimeCoordinator", reset, "saveRules"),
                recorded("RuntimeCoordinator", reset, "saveCollections")
            ],
            "Sources/KeyPathAppKit/Services/Karabiner/KarabinerConverterService+LauncherPersistence.swift": [
                recorded("KarabinerConverterService", """
                static func persistLauncherMappings(_ newMappings: [LauncherMapping],
                    store: RuleCollectionStore = .shared) async throws
                """, "saveCollections")
            ]
        ]
    }

    /// A second type, nested helper or overload cannot inherit a declaration's allowance.
    private func site(for reference: DeclReferenceExprSyntax, method: String) -> Site {
        var owners: [String] = []
        var functions: [String] = []
        var ancestor = reference.parent
        while let node = ancestor {
            if let function = node.as(FunctionDeclSyntax.self) {
                let header = function.with(\.body, nil).with(\.attributes, [])
                functions.append(tokens(header))
            } else if let ext = node.as(ExtensionDeclSyntax.self) {
                owners.append(ext.extendedType.trimmedDescription)
            } else if let type = node.asProtocol(NamedDeclSyntax.self) {
                owners.append(type.name.text)
            }
            ancestor = node.parent
        }
        // A method value can be invoked many times. Never let it replace a recorded direct call.
        let expression = reference.parent?.as(MemberAccessExprSyntax.self).map(Syntax.init) ?? Syntax(reference)
        let direct = expression.parent?.as(FunctionCallExprSyntax.self)?.calledExpression.id == expression.id
        return Site(owner: owners.reversed().joined(separator: "."),
                    function: functions.reversed().joined(separator: "."), method: method, direct: direct)
    }

    private func references(_ source: String, to methods: Set<String> = ["saveRules", "saveCollections"]) -> [Site] {
        guard methods.contains(where: source.contains) else { return [] }
        let tree = Parser.parse(source: source)
        XCTAssertFalse(tree.hasError, "Cannot audit store references in invalid Swift")
        return tree.tokens(viewMode: .sourceAccurate).compactMap { token in
            guard let method = token.identifier?.name, methods.contains(method),
                  let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return nil }
            return site(for: reference, method: method)
        }
    }

    private func violations(_ source: String, allowed: [Site]) -> [String] {
        let found = Dictionary(references(source).map { ($0, 1) }, uniquingKeysWith: +)
        let expected = Dictionary(allowed.map { ($0, 1) }, uniquingKeysWith: +)
        return Set(found.keys).union(expected.keys).compactMap { site in
            guard found[site] != expected[site] else { return nil }
            let action = site.direct ? "calls" : "captures"
            return "\(site.owner) \(site.function) \(action) \(site.method) \(found[site, default: 0]) times, expected \(expected[site, default: 0])"
        }
    }

    func testOnlyRecordedFunctionsWriteDirectlyToRuleStores() throws {
        var outstanding = legacy
        var issues: [String] = []
        for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources")) {
            let path = LintScanner.relativePath(file)
            let allowed = outstanding.removeValue(forKey: path) ?? []
            let source = try String(contentsOf: file, encoding: .utf8)
            for issue in violations(source, allowed: allowed) {
                issues.append("\(path) • \(issue)")
            }
        }
        issues += outstanding.keys.map { "\($0) • remove the obsolete allowance" }
        XCTAssertTrue(issues.isEmpty, """
        Route edits through the existing owner. Remove retired references from this test in the same change.
        See docs/architecture/decision-ownership.md
        \(issues.sorted().joined(separator: "\n"))
        """)
    }

    /// Other files cannot make a `CheckedEdit`, so they cannot call `commit`. Inside
    /// the owner's own file the compiler allows it, so allow only the call in `edit`.
    func testOnlyTheSharedEditCommits() throws {
        for owner in ["RulesFacade"] {
            let source = try String(contentsOf: LintScanner.path("Sources/KeyPathRulesCore/\(owner).swift"), encoding: .utf8)
            XCTAssertEqual(commitsOutsideEdit(source), [], owner)
            XCTAssertEqual(references(source, to: ["commit"]).count, 1, owner)
        }
        let bypass = "struct RulesFacade { func quick() async throws { try await store.commit(.init(rules: [], original: nil)) } }"
        XCTAssertEqual(commitsOutsideEdit(bypass).count, 1)
    }

    private func commitsOutsideEdit(_ source: String) -> [String] {
        references(source, to: ["commit"]).filter { !$0.direct || !$0.function.hasPrefix("private func edit <") }.map(\.function)
    }

    func testDetectsASecondWriterAndAnEqualCountMoveWithinTheSameFile() {
        let allowed = [recorded("Owner", "func edit()", "saveRules")]
        let write = "try await store.saveRules(rules)"
        func issues(_ source: String) -> [String] {
            violations("struct Owner { \(source) }", allowed: allowed)
        }
        XCTAssertTrue(issues("func edit() { \(write) }").isEmpty)
        XCTAssertFalse(violations(write, allowed: []).isEmpty)
        XCTAssertFalse(issues("func edit() { let persist = store.saveRules; try await persist(rules) }").isEmpty)
        XCTAssertFalse(issues("func edit() { \(write); \(write) }").isEmpty)
        XCTAssertFalse(issues("func edit() {}\nfunc parallel() { \(write) }").isEmpty)
        XCTAssertFalse(issues("func edit() { \(write) }\nfunc other() { try await store.saveCollections([]) }").isEmpty)
        XCTAssertFalse(issues("func edit() {}").isEmpty)
        XCTAssertTrue(violations("func edit() {}", allowed: []).isEmpty)
    }

    func testAnOverloadNestedHelperOrDifferentTypeCannotTakeOverTheOriginalSave() {
        let allowed = [recorded("RulesFacade", "func edit(input: String) throws", "saveRules")]
        let write = "try store.saveRules([])"
        let original = "func edit(input: String) throws"
        let overload = "func edit(input: Int) throws"
        func issues(_ source: String) -> [String] {
            violations("struct RulesFacade { \(source) }", allowed: allowed)
        }
        XCTAssertTrue(issues("func edit(input: /* key */ String) throws { \(write) }").isEmpty)
        XCTAssertTrue(issues("\(overload) {}\n\(original) { \(write) }").isEmpty)
        XCTAssertFalse(issues("\(overload) { \(write) }\n\(original) {}").isEmpty)
        XCTAssertFalse(issues("\(original) { func other() throws { \(write) } }").isEmpty)
        XCTAssertFalse(violations("struct Other { \(original) { \(write) } }", allowed: allowed).isEmpty)
        XCTAssertTrue(issues("\(original) { let text = \"}\"; /* } */ \(write) }").isEmpty)
    }

    func testAnExtensionOnAStoreCannotStartAnotherWritePath() {
        let source = """
        extension CustomRulesStore {
            func saveImportedRules(_ rules: [CustomRule]) throws {
                try saveRules(rules)
            }
        }
        """
        XCTAssertEqual(references(source).map(\.method), ["saveRules"])
        XCTAssertTrue(references("package func saveRules(_ rules: [CustomRule]) throws {}").isEmpty)
        XCTAssertTrue(references("let saveRules = false").isEmpty)
    }

    func testPassingAStoreMethodAsAValueIsStillAReference() {
        let source = """
        extension CustomRulesStore {
            func importRules(_ rules: [CustomRule]) throws {
                let persist = saveRules
                try persist(rules)
            }
        }
        """
        XCTAssertEqual(references(source).map(\.method), ["saveRules"])
        XCTAssertEqual(references("let write = `saveCollections`").map(\.method), ["saveCollections"])
        XCTAssertEqual(references("try perform(using: saveRules)").map(\.method), ["saveRules"])
    }

    func testStoreReferencesAreIndependentOfLineBreaksAndComments() {
        XCTAssertEqual(references("store\n . /* formatting */ saveRules (rules)\nlet write = store.saveCollections").map(\.method),
                       ["saveRules", "saveCollections"])
        XCTAssertEqual(references("store?.`saveRules`([])").map(\.method), ["saveRules"])
        XCTAssertTrue(references("// store.saveRules([])\nlet label = \"store.saveCollections\"\nstore.saveRulesLater()").isEmpty)
        XCTAssertEqual(references(#"let label = "saved \(try store.saveRules([]))""#).map(\.method), ["saveRules"])
    }
}
