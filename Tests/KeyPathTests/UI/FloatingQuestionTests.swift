import AppKit
@testable import KeyPathAppKit
import XCTest

/// A question about a script or a link opens over whatever app is in front, and typing stays there.
@MainActor
final class FloatingQuestionTests: XCTestCase {
    private func show(title: String = "Run this script?", message: String = "message", at time: ContinuousClock.Instant = .now, _ onChoice: @escaping (Int) -> Void = { _ in }) -> FloatingQuestion {
        _ = NSApplication.shared
        return FloatingQuestion.show(
            title: title,
            message: message,
            choices: [.init(title: "Run Once", identifier: "a"), .init(title: "Cancel", identifier: "b")],
            at: time,
            onChoice: onChoice
        )
    }

    func testItLeavesTheFrontAndTheKeyboardAlone() {
        let question = show()
        defer { question.choose(1) }
        XCTAssertTrue(question.panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(question.panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(question.panel.canHide, "The launcher can hide KeyPath while it is open")
        XCTAssertFalse(question.panel.hidesOnDeactivate)
        XCTAssertGreaterThan(question.panel.level.rawValue, NSWindow.Level.floating.rawValue, "The on-screen keyboard floats, and would cover it")
        XCTAssertTrue(question.panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(question.panel.isVisible)
        XCTAssertFalse(question.panel.isKeyWindow)
        XCTAssertEqual(question.panel.contentView?.acceptsFirstMouse(for: nil), true)
    }

    func testItAnswersOnceAndCloses() {
        var answers: [Int] = []
        let question = show { answers.append($0) }
        question.choose(0)
        question.choose(1)
        XCTAssertEqual(answers, [0])
        XCTAssertFalse(question.panel.isVisible)
    }

    /// It can open under the pointer, in the middle of a double-click.
    func testAClickMeantForSomethingElseDoesNotAnswer() {
        var answers: [Int] = []
        let question = show { answers.append($0) }
        question.press(0)
        XCTAssertEqual(answers, [])
        XCTAssertTrue(question.panel.isVisible)
        question.press(0, at: .now + .seconds(1))
        XCTAssertEqual(answers, [0])
    }

    func testReturnDoesNotAnswerAndEscapeRefuses() throws {
        var answers: [Int] = []
        let question = show(at: .now - .seconds(1)) { answers.append($0) }
        defer { question.choose(1) }
        func type(_ characters: String, _ code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: question.panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ))
            _ = question.panel.performKeyEquivalent(with: event)
        }
        try type("\r", 36)
        XCTAssertEqual(answers, [])
        try type("\u{1b}", 53)
        XCTAssertEqual(answers, [1])
    }

    /// A web page chooses how long a link is, and the buttons have to stay on the screen.
    func testALongLinkDoesNotPushTheButtonsAway() {
        let long = String(repeating: "keypath://rule/something\n", count: 2000)
        for question in [show(message: long), show(title: long), show(title: long, message: long)] {
            XCTAssertLessThan(question.panel.frame.height, 600)
            question.choose(1)
        }
    }

    /// The window once took all the height it could, and its buttons were behind the Dock.
    func testAnOrdinaryQuestionIsNoTallerThanItsText() {
        let short = show(message: "/Users/me/script.sh")
        let longer = show(message: "/Users/me/script.sh\n\nScripts can run any command.\nRun it only if you trust it.")
        XCTAssertLessThan(short.panel.frame.height, 270)
        XCTAssertGreaterThan(longer.panel.frame.height, short.panel.frame.height + 30)
        XCTAssertLessThan(longer.panel.frame.height, 330)
        for question in [short, longer] {
            question.choose(1)
        }
    }
}
