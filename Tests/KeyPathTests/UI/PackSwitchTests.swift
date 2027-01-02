@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// Switching packs turns the old ones off first. If the page closed before the new one was on, they
/// stayed off. Each way a switch can end now keeps them or puts them back, once.
@MainActor
final class PackSwitchTests: XCTestCase {
    private var putBack: [PackChange] = []

    private func change(_ packID: String, from: Int, to: Int) -> PackChange {
        PackChange(packID: packID, before: state(from), after: state(to))
    }

    private func state(_ number: Int) -> PackChange.State {
        let rule = CustomRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(number)")!,
                              input: "a", action: .keystroke(key: "b"), createdAt: Date(timeIntervalSince1970: 0))
        return .init(rules: .init(collections: [], customRules: [rule]), packs: [:])
    }

    /// Two packs turned off to make room, and their question not yet asked.
    private func halfway() -> PackSwitch {
        let packSwitch = PackSwitch { change in
            self.putBack.append(change)
            return change
        }
        packSwitch.madeRoom(change("new", from: 1, to: 2))
        packSwitch.madeRoom(change("new", from: 2, to: 3))
        return packSwitch
    }

    private var both: PackChange {
        change("new", from: 1, to: 3)
    }

    func testAQuestionNobodyCanSeeIsCancelled() async throws {
        let packSwitch = halfway()
        packSwitch.pageClosed()
        _ = try await packSwitch.ask { XCTFail("The page is gone.") }
        XCTAssertEqual(putBack, [both])
    }

    func testClosingThePageDuringItsQuestionCancels() async throws {
        let packSwitch = halfway()
        var asked = false
        _ = try await packSwitch.ask { asked = true }
        XCTAssertTrue(asked)
        XCTAssertEqual(putBack, [])
        packSwitch.pageClosed()
        packSwitch.pageClosed()
        await packSwitch.queue.run {}
        XCTAssertEqual(putBack, [both])
    }

    func testAnAnsweredSwitchGoesOnWithoutThePage() async throws {
        let packSwitch = halfway()
        _ = try await packSwitch.ask {}
        packSwitch.answered()
        packSwitch.pageClosed()
        await packSwitch.queue.run {}
        XCTAssertEqual(putBack, [])
        XCTAssertEqual(packSwitch.finish(change("new", from: 3, to: 4)), change("new", from: 1, to: 4))
        _ = try await packSwitch.cancel()
        XCTAssertEqual(putBack, [], "A finished switch has nothing to put back.")
    }

    func testCancelPutsThemBackOnce() async throws {
        let packSwitch = halfway()
        _ = try await packSwitch.cancel()
        _ = try await packSwitch.cancel()
        XCTAssertEqual(putBack, [both])
    }

    /// The window controller tells the switch, both when the window closes and when another pack takes the page.
    func testTheWindowSaysWhenItsPageIsGone() async throws {
        let keyboard = try OffscreenKeyboard(showing: false)
        defer { keyboard.stop() }
        let controller = PackDetailWindowController(overlay: keyboard.overlay)
        let window = OffscreenWindow()
        let first = halfway()
        controller.place(NSView(), for: PackRegistry.homeRowMods, packSwitch: first, fromOverlay: false) { window }
        _ = try await first.ask {}

        let second = halfway()
        controller.place(NSView(), for: PackRegistry.launcher, packSwitch: second, fromOverlay: false) { window }
        await first.queue.run {}
        XCTAssertEqual(putBack, [both])

        _ = try await second.ask {}
        window.close()
        for _ in 0 ..< 100 where controller.currentPackID != nil {
            await Task.yield()
        }
        await second.queue.run {}
        XCTAssertEqual(putBack, [both, both])
    }

    /// The one place a page turns a pack off for another, and the two that remember it.
    func testThePageRecordsEveryPackItTurnsOffToMakeRoom() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit/UI/Gallery"), patterns: [
            #"\.uninstall\(packID: (?!pack\.id\b|managingPackID\b)"#, #"\.following\("#
        ])
        XCTAssertEqual(lines.count, 3, "Turning a pack off for another goes through PackSwitch.madeRoom.\n\(lines.joined(separator: "\n"))")
    }
}
