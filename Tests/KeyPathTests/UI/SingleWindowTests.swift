@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// Setup and the pack page took a window in the Dock for a closed one and opened a second. The
/// first one's close then cleared away what belonged to the second.
@MainActor
final class SingleWindowTests: XCTestCase {
    func testAWindowInTheDockComesBack() throws {
        let single = SingleWindow()
        let window = OffscreenWindow()
        single.show(window) { XCTFail("It was never closed.") }
        window.miniaturize(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(try XCTUnwrap(single.bringBack()) === window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.timesBroughtForward, 2)
    }

    func testAnEarlierWindowsCloseLeavesTheCurrentOneAlone() async {
        let single = SingleWindow()
        let first = OffscreenWindow()
        let second = OffscreenWindow()
        var closed: [String] = []
        single.show(first) { closed.append("first") }
        first.close()
        XCTAssertNil(single.open)
        XCTAssertEqual(closed, [], "It finishes just after the window does.")

        // Opened again before that: the first one finishes now, and only once.
        XCTAssertNil(single.bringBack())
        XCTAssertEqual(closed, ["first"])
        await withCheckedContinuation { done in
            single.show(second) { closed.append("second"); done.resume() }
            first.close()
            XCTAssertTrue(single.open === second)
            second.close()
        }
        XCTAssertEqual(closed, ["first", "second"])
        XCTAssertNil(single.bringBack())
    }

    func testAPackPageInTheDockIsReusedForTheNextPack() throws {
        let keyboard = try OffscreenKeyboard(showing: true)
        defer { keyboard.stop() }
        let controller = PackDetailWindowController(overlay: keyboard.overlay)
        let window = OffscreenWindow()
        controller.place(NSView(), for: PackRegistry.homeRowMods, packSwitch: PackSwitch(undo: { _ in nil }, tellWithoutPage: { _ in }), fromOverlay: true) { window }
        window.miniaturize(nil)
        controller.place(NSView(), for: PackRegistry.launcher, packSwitch: PackSwitch(undo: { _ in nil }, tellWithoutPage: { _ in }), fromOverlay: true) {
            XCTFail("A second window")
            return OffscreenWindow()
        }
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(controller.currentPackID, PackRegistry.launcher.id)
    }
}
