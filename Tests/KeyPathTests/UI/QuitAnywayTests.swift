import AppKit
@testable import KeyPathAppKit
import XCTest

@MainActor
final class QuitAnywayTests: XCTestCase {
    /// Quitting can leave Caps Lock changed, so the keys people press without reading must not do it.
    func testReturnAndEscapeKeepKeyPathOpen() async throws {
        for (characters, keyCode) in [("\r", UInt16(36)), ("\u{1b}", 53)] {
            let quits = try await quitsAfterPressing(characters, keyCode: keyCode)
            XCTAssertEqual(quits, 0, "Key code \(keyCode)")
        }
    }

    private func quitsAfterPressing(_ characters: String, keyCode: UInt16) async throws -> Int {
        _ = NSApplication.shared
        var panel: NSPanel?
        let opened = XCTestExpectation(description: "Question opened")
        var quits = 0
        RuleQuestionWindow.offerToQuitAnyway(present: { panel = $0; $0.orderFront(nil); opened.fulfill() }, quit: { quits += 1 })
        await fulfillment(of: [opened], timeout: hangLimit)
        let window = try XCTUnwrap(panel)
        window.contentView?.layoutSubtreeIfNeeded()
        let closed = XCTNSNotificationExpectation(name: NSWindow.willCloseNotification, object: window)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
        XCTAssertTrue(window.performKeyEquivalent(with: key), "Key code \(keyCode)")
        await fulfillment(of: [closed], timeout: hangLimit)
        await Task.yield()
        return quits
    }
}
