@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// Switching packs turns the old ones off first. If the page closed before the new one was on, they
/// stayed off. Each way a switch can end now keeps them or puts them back, once.
@MainActor
final class PackSwitchTests: XCTestCase {
    private var putBack: [PackChange] = []
    private var undoResult: (PackChange) throws -> PackChange? = { $0 }
    private var told: [String] = []

    private struct Refused: LocalizedError {
        let errorDescription: String? = "The disk is full."
    }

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
        let packSwitch = PackSwitch(undo: { change in
            self.putBack.append(change)
            return try self.undoResult(change)
        }, tellWithoutPage: { self.told.append($0) })
        packSwitch.madeRoom(change("new", from: 1, to: 2))
        packSwitch.madeRoom(change("new", from: 2, to: 3))
        return packSwitch
    }

    private var both: PackChange {
        change("new", from: 1, to: 3)
    }

    func testAQuestionNobodyCanSeeIsCancelled() async {
        let packSwitch = halfway()
        packSwitch.pageClosed()
        _ = await packSwitch.ask { XCTFail("The page is gone.") }
        XCTAssertEqual(putBack, [both])
    }

    func testClosingThePageDuringItsQuestionCancels() async {
        let packSwitch = halfway()
        var asked = false
        _ = await packSwitch.ask { asked = true }
        XCTAssertTrue(asked)
        XCTAssertEqual(putBack, [])
        packSwitch.pageClosed()
        packSwitch.pageClosed()
        await packSwitch.queue.run {}
        XCTAssertEqual(putBack, [both])
    }

    func testAnAnsweredSwitchGoesOnWithoutThePage() async {
        let packSwitch = halfway()
        _ = await packSwitch.ask {}
        packSwitch.answered()
        packSwitch.pageClosed()
        await packSwitch.queue.run {}
        XCTAssertEqual(putBack, [])
        XCTAssertEqual(packSwitch.finish(change("new", from: 3, to: 4)), change("new", from: 1, to: 4))
        _ = await packSwitch.cancel()
        XCTAssertEqual(putBack, [], "A finished switch has nothing to put back.")
    }

    func testCancelPutsThemBackOnce() async {
        let packSwitch = halfway()
        _ = await packSwitch.cancel()
        _ = await packSwitch.cancel()
        XCTAssertEqual(putBack, [both])
    }

    /// The page that asked is gone, so what went wrong is said somewhere else.
    func testAPageThatIsGoneStillSaysWhatWentWrong() async {
        for (result, message) in [
            ({ _ in throw Refused() }, ["The disk is full."]),
            ({ _ in nil }, ["Could not undo this change. Your current rules were kept."]),
            ({ _ in throw CancellationError() }, []),
            ({ $0 }, []),
        ] as [((PackChange) throws -> PackChange?, [String])] {
            undoResult = result
            told = []
            let packSwitch = halfway()
            _ = await packSwitch.ask {}
            packSwitch.pageClosed()
            await packSwitch.queue.run {}
            XCTAssertEqual(told, message)
        }
    }

    /// An option kept inside a question was lost when another question followed it, while the page still showed it.
    func testOptionsWaitThroughEveryQuestionAndAreTakenOnceInOrder() async {
        let packSwitch = halfway()
        var saved: [String] = []
        _ = await packSwitch.ask {}
        XCTAssertEqual(packSwitch.settle(isOn: false) { saved.append("first") }, .waits)
        packSwitch.answered()
        _ = await packSwitch.ask {}
        XCTAssertEqual(packSwitch.settle(isOn: false) { saved.append("second") }, .waits)
        packSwitch.answered()
        XCTAssertEqual(saved, [])
        await packSwitch.takeWaitingOptions()?()
        XCTAssertEqual(saved, ["first", "second"])
        XCTAssertNil(packSwitch.takeWaitingOptions(), "An option is saved or dropped once.")
    }

    func testAnOptionIsSavedOnlyOnAPackThatIsOn() {
        let packSwitch = halfway()
        XCTAssertEqual(packSwitch.settle(isOn: true) {}, .save)
        XCTAssertEqual(packSwitch.settle(isOn: false) {}, .drop)
        XCTAssertNil(packSwitch.takeWaitingOptions())
    }

    /// Yes and no each have one path, which saves or drops the options that waited.
    func testAPageHasOneWayToEndAQuestion() throws {
        let closing = try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit/UI/Gallery"), patterns: [
            #"(installPreview|packConflict) = nil"#, #"packSwitch\.answered\("#
        ])
        XCTAssertEqual(closing.count, 3, "Only closeQuestion ends one. Use accept or refuse.\n\(closing.joined(separator: "\n"))")
    }

    func testAMessageGoesToThePageOnlyWhileThereIsOne() {
        let packSwitch = halfway()
        var onPage: [String] = []
        packSwitch.tell("open") { onPage.append($0) }
        packSwitch.pageClosed()
        packSwitch.tell("closed") { onPage.append($0) }
        XCTAssertEqual(onPage, ["open"])
        XCTAssertEqual(told, ["closed"])
    }

    /// Forgetting them before they were back left nothing to try again with.
    func testPacksThatCouldNotComeBackAreStillRecorded() async {
        let packSwitch = halfway()
        undoResult = { _ in throw Refused() }
        let message = await packSwitch.cancel()
        XCTAssertEqual(message, "The disk is full.")
        undoResult = { $0 }
        let again = await packSwitch.cancel()
        XCTAssertNil(again)
        XCTAssertEqual(putBack, [both, both])
    }

    /// The window controller tells the switch, both when the window closes and when another pack takes the page.
    func testTheWindowSaysWhenItsPageIsGone() async throws {
        let keyboard = try OffscreenKeyboard(showing: false)
        defer { keyboard.stop() }
        let controller = PackDetailWindowController(overlay: keyboard.overlay)
        let window = OffscreenWindow()
        let first = halfway()
        controller.place(NSView(), for: PackRegistry.homeRowMods, packSwitch: first, fromOverlay: false) { window }
        _ = await first.ask {}

        let second = halfway()
        controller.place(NSView(), for: PackRegistry.launcher, packSwitch: second, fromOverlay: false) { window }
        await first.queue.run {}
        XCTAssertEqual(putBack, [both])

        _ = await second.ask {}
        window.close()
        for _ in 0 ..< 100 where controller.currentPackID != nil {
            await Task.yield()
        }
        await second.queue.run {}
        XCTAssertEqual(putBack, [both, both])
    }

    /// A page never turns another pack off by itself, and two places remember those that are off.
    func testThePageRecordsEveryPackItTurnsOffToMakeRoom() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit/UI/Gallery"), patterns: [
            #"\.uninstall\(packID: (?!pack\.id\b|managingPackID\b)"#, #"\.following\("#
        ])
        XCTAssertEqual(lines.count, 2, "Turning a pack off for another goes through PackInstaller.makeRoom.\n\(lines.joined(separator: "\n"))")
    }

    /// Quit did not wait, and the packs that were turned off stayed off.
    func testQuittingPutsThemBackFirst() async throws {
        let keyboard = try OffscreenKeyboard(showing: false)
        addTeardownBlock { @MainActor in keyboard.stop() }
        for (name, leave) in [
            ("asking", { _ in }),
            ("just closed", { $0.closeWindow() }),
        ] as [(String, (PackDetailWindowController) -> Void)] {
            putBack = []
            let controller = PackDetailWindowController(overlay: keyboard.overlay)
            let packSwitch = halfway()
            controller.place(NSView(), for: PackRegistry.launcher, packSwitch: packSwitch, fromOverlay: false) { OffscreenWindow() }
            _ = await packSwitch.ask {}
            leave(controller)
            await controller.finishBeforeQuitting()
            XCTAssertEqual(putBack, [both], name)
            await controller.finishBeforeQuitting()
            XCTAssertEqual(putBack, [both], name)
        }
    }

    func testQuittingWaitsForAChangeThatHasBegun() async throws {
        let keyboard = try OffscreenKeyboard(showing: false)
        addTeardownBlock { @MainActor in keyboard.stop() }
        let controller = PackDetailWindowController(overlay: keyboard.overlay)
        let packSwitch = halfway()
        controller.place(NSView(), for: PackRegistry.launcher, packSwitch: packSwitch, fromOverlay: false) { OffscreenWindow() }
        var saved = false
        packSwitch.queue.add {
            await Task.yield()
            saved = true
        }
        await controller.finishBeforeQuitting()
        XCTAssertTrue(saved)
        XCTAssertEqual(putBack, [])
        XCTAssertTrue(packSwitch.pageIsOpen, "An update that can't quit leaves the page as it was")
    }

    /// Turning remapping off comes after this, so a change that never ends must not hold it up.
    func testQuittingDoesNotWaitForever() async throws {
        let keyboard = try OffscreenKeyboard(showing: false)
        addTeardownBlock { @MainActor in keyboard.stop() }
        let controller = PackDetailWindowController(overlay: keyboard.overlay)
        let packSwitch = halfway()
        controller.place(NSView(), for: PackRegistry.launcher, packSwitch: packSwitch, fromOverlay: false) { OffscreenWindow() }
        let (never, end) = AsyncStream<Void>.makeStream()
        packSwitch.queue.add { for await _ in never {} }
        await controller.finishBeforeQuitting(within: .milliseconds(20))
        end.finish()
    }
}
