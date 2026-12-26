import AppKit
@testable import KeyPathAppKit
import KeyPathRulesCore
import SwiftUI
import XCTest

/// Practice on the drawn key. Offering, ending and undoing it are in MapperCombinationTests.
@MainActor
final class MapperTryItTests: XCTestCase {
    private enum Event { case press, release, timeUp }

    private func tryIt(_ behavior: AddedBehavior, _ actions: [KeyAction]) throws -> MapperTryIt {
        let saved: MappingBehavior = behavior == .hold
            ? .dualRole(DualRoleBehavior(tapAction: actions[0], holdAction: actions[1], holdTimeout: 250))
            : .tapOrTapDance(.tapDance(TapDanceBehavior(windowMs: 200, steps: actions.map { TapDanceStep(label: "", action: $0) })))
        let rule = CustomRule(input: "f", action: actions[0], behavior: saved)
        return try XCTUnwrap(MapperTryIt(rule: rule, behavior: behavior, keyCode: 3, keyLabel: "F"))
    }

    func testPressesReachTheStepTheEngineWould() throws {
        let f = KeyAction.keystroke(key: "f"), tab = KeyAction.keystroke(key: "tab"), esc = KeyAction.keystroke(key: "esc")
        let tap: [Event] = [.press, .release]
        let cases: [(String, AddedBehavior, [KeyAction], [Event], Int?)] = [
            ("held", .hold, [f, tab], [.press, .timeUp], 1),
            ("held, then let go", .hold, [f, tab], [.press, .timeUp, .release], 1),
            ("quick tap", .hold, [f, tab], tap, 0),
            ("late timer after a tap", .hold, [f, tab], tap + [.timeUp], 0),
            ("still undecided", .hold, [f, tab], [.press], nil),
            ("one tap, waiting", .multiTap(2), [f, tab], tap, nil),
            ("one tap", .multiTap(2), [f, tab], tap + [.timeUp], 0),
            ("two taps", .multiTap(2), [f, tab], tap + tap, 1),
            ("two of three taps", .multiTap(3), [f, tab, esc], tap + tap + [.timeUp], 1),
            ("three taps", .multiTap(3), [f, tab, esc], tap + tap + tap, 2),
            ("a fresh start after two taps", .multiTap(2), [f, tab], tap + tap + tap + [.timeUp], 0)
        ]
        for (name, behavior, actions, events, expected) in cases {
            var rehearsal = try MapperRehearsal(tryIt(behavior, actions))
            for event in events {
                switch event {
                case .press: rehearsal.press()
                case .release: rehearsal.release()
                case .timeUp: rehearsal.timeUp()
                }
            }
            XCTAssertEqual(rehearsal.step, expected, name)
            XCTAssertEqual(rehearsal.reachedGoal, expected == actions.count - 1, name)
        }
    }

    /// Something practice must not do is worded as what would happen.
    func testResultsSayWhatWouldHappen() throws {
        let cases: [(KeyAction, String)] = [
            (.launchApp(name: "Example", bundleId: nil), "Would open"),
            (.openURL("example.com"), "Would open"),
            (.openFolder(path: "/tmp/Example", name: "Example"), "Would open"),
            (.runScript(path: "/tmp/example.sh", name: "Example"), "Would run"),
            (.rawKanata("(layer-while-held nav)"), "Turns on the"),
            (.keystroke(key: "lctl"), "Holds down")
        ]
        for (action, expected) in cases {
            let result = try tryIt(.hold, [.keystroke(key: "f"), action]).result(1)
            XCTAssertTrue(result.hasPrefix(expected), result)
            XCTAssertFalse(result.contains("("), "command text must not show: \(result)")
        }
    }

    /// The drawer is about 200 points wide and has little height to spare.
    func testPracticeFitsTheDrawer() throws {
        let practice = try tryIt(.hold, [.keystroke(key: "f"), .keystroke(key: "lctl")])
        for line in [
            MapperStatusLine(message: "✓ Saved", isError: false, onTryIt: {}, onUndo: {}, onDismiss: {}),
            MapperStatusLine(message: practice.instruction, isError: false, practice: practice, onUndo: {}, onDismiss: {})
        ] {
            let hosted = NSHostingView(rootView: line.frame(width: 200))
            hosted.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hosted.fittingSize.height, 0)
            XCTAssertLessThanOrEqual(hosted.fittingSize.height, line.practice == nil ? 60 : 130)
        }
    }
}
