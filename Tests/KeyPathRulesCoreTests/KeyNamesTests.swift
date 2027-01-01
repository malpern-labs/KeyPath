@testable import KeyPathRulesCore
import XCTest

final class KeyNamesTests: XCTestCase {
    /// Loading the table traps if two keys claim one spelling. This also finds a key no name leads back to.
    func testEveryNameLeadsBackToItsKey() {
        for key in KeyNames.all {
            for name in key.spellings {
                XCTAssertEqual(name, name.lowercased(), "a name is looked up in lower case")
                XCTAssertEqual(KeyNames.key(name)?.kanata, key.kanata, name)
                XCTAssertEqual(KeyNames.key(name.uppercased())?.kanata, key.kanata, name)
            }
        }
        XCTAssertNil(KeyNames.key("hello"))
    }

    func testACodeIsOneKeyAndItsNamesAgree() {
        for code in UInt16(0) ... 130 {
            guard let key = KeyNames.key(code: code) else { continue }
            XCTAssertEqual(KanataKeyCodeMap.keyCode(for: key.kanata), code)
            if let event = key.event { XCTAssertEqual(KanataKeyCodeMap.overlayName(for: code), event) }
        }
        XCTAssertEqual(KeyNames.key(code: 114)?.kanata, "ins", "a Mac's Help key is a PC's Insert")
        XCTAssertEqual(KeyNames.key("insert")?.code, 114)
    }

    func testTheNumberPadKeepsTypingInTheNavigationLayer() throws {
        let layout = try XCTUnwrap(PhysicalLayout.find(id: "ansi-100"))
        let blocked = KanataConfiguration.navigationUnmappedKeys(excluding: [], keyCodes: layout.keys.map(\.keyCode))
        XCTAssertTrue(blocked.contains("q"))
        XCTAssertEqual(blocked.filter { $0.hasPrefix("kp") || $0 == "nlck" }, [])
    }

    /// What the app suggests must be what the configuration then holds.
    func testEveryOfferedNameBecomesItsKeyAndNotText() {
        for key in KeyNames.all {
            XCTAssertEqual(KanataKeyConverter.convertToKanataKey(key.typed), key.kanata)
            XCTAssertEqual(KanataKeyConverter.convertToKanataSequence(key.typed), key.kanata)
            XCTAssertTrue(CustomRuleValidator.isValidKey(key.typed), key.typed)
        }
    }
}
