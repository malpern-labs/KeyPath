@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class CapsWordCatalogTests: XCTestCase {
    func testSearchFindsStandaloneRowEvenWithoutMatchingCollections() {
        for query in ["", "Caps Word", "capsword", "caps-word", "Both Shift"] {
            let items = CategorizedItem.catalog([], includeCapsWord: CapsWordCatalogRow.matches(query))
            XCTAssertEqual(items.map(\.id), ["header-productivity", "caps-word"], query)
        }
        XCTAssertFalse(CapsWordCatalogRow.matches("window snapping"))
        XCTAssertTrue(CategorizedItem.catalog([], includeCapsWord: false).isEmpty)
    }

    func testFullCatalogHasOneEntryAndNoTriggerByDefault() {
        let items = CategorizedItem.catalog(RuleCollectionCatalog().defaultCollections(), includeCapsWord: true)
        XCTAssertEqual(items.filter { $0.id == "caps-word" }.count, 1)
        XCTAssertFalse(CapsWordTriggers([]).active)
    }
}
