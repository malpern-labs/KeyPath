import Foundation
import XCTest

/// New text was added in English only, warnings included, and nothing said so.
final class JapaneseLintTests: XCTestCase {
    func testNewTextIsAlsoInJapanese() throws {
        let allowed = 569
        let url = LintScanner.path("Sources/KeyPathAppKit/Resources/Localizable.xcstrings")
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        XCTAssertGreaterThan(strings.count, 4000)
        let missing = strings.filter { key, entry in
            key.contains(where: \.isLetter) && entry["shouldTranslate"] as? Bool != false && entry["extractionState"] as? String != "stale"
                && (entry["localizations"] as? [String: Any])?["ja"] == nil
        }.keys.sorted()
        XCTAssertEqual(missing.count, allowed, """
        If this went up, translate the text you added in Localizable.xcstrings. `git diff` on that file shows which.
        If it went down, lower the number.
        """)
    }
}
