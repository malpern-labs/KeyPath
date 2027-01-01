@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class CapsWordCatalogTests: XCTestCase {
    func testSearchFindsStandaloneRowEvenWithoutMatchingCollections() {
        for query in ["", "Caps Word", "capsword", "caps-word", "Both Shift"] {
            let items = CategorizedItem.catalog([], includeCapsWord: CapsWordCatalogRow.matches(query), includeKindaVim: false)
            XCTAssertEqual(items.map(\.id), ["header-productivity", "caps-word"], query)
        }
        XCTAssertFalse(CapsWordCatalogRow.matches("window snapping"))
        XCTAssertTrue(CategorizedItem.catalog([], includeCapsWord: false, includeKindaVim: false).isEmpty)
    }

    func testFullCatalogHasOneEntryAndNoTriggerByDefault() {
        let items = CategorizedItem.catalog(RuleCollectionCatalog().defaultCollections(), includeCapsWord: true, includeKindaVim: true)
        XCTAssertEqual(items.filter { $0.id == "caps-word" }.count, 1)
        XCTAssertFalse(CapsWordTriggers([]).active)
    }

    func testKindaVimIsFoundByItsOwnName() {
        for query in ["kindavim", "KindaVim", "kinda"] {
            XCTAssertTrue(RulesTabView.packRow(PackRegistry.kindaVim, matches: query), query)
        }
        XCTAssertFalse(RulesTabView.packRow(PackRegistry.kindaVim, matches: "row arrows"))
        XCTAssertTrue(RulesTabView.packRow(PackRegistry.keystrokeHistory, aliases: ["debug"], matches: "debug"))

        // Vim Navigation doesn't match "kindavim", so nothing else is listed.
        let alone = CategorizedItem.catalog([], includeCapsWord: false, includeKindaVim: true)
        XCTAssertEqual(alone.map(\.id), ["header-navigation", "kindavim"])
    }

    func testKindaVimStaysOnceBesideVimNavigation() throws {
        let ids = CategorizedItem.catalog(
            RuleCollectionCatalog().defaultCollections(), includeCapsWord: false, includeKindaVim: true
        ).map(\.id)
        XCTAssertEqual(ids.filter { $0 == "kindavim" }.count, 1)
        let vim = try XCTUnwrap(ids.firstIndex(of: "collection-\(RuleCollectionIdentifier.vimNavigation.uuidString)"))
        XCTAssertEqual(ids[vim + 1], "kindavim")
    }
}
