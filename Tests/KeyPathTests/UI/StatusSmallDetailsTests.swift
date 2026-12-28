@testable import KeyPathAppKit
import XCTest

@MainActor
final class StatusSmallDetailsTests: XCTestCase {
    private typealias Status = StatusSettingsTabView

    /// The check mark draws itself only after a problem, never on opening the window
    /// or switching the runtime back on.
    func testTheCheckMarkDrawsOnlyAfterAProblem() {
        typealias Level = Status.OverallHealthLevel
        let cases: [(Level, Level, Bool)] = [
            (.warning, .success, true),
            (.critical, .success, true),
            (.checking, .success, false),
            (.disabled, .success, false),
            (.success, .success, false),
            (.warning, .critical, false),
            (.success, .warning, false)
        ]
        for (old, new, expected) in cases {
            XCTAssertEqual(Status.isJustFixed(from: old, to: new), expected, "\(old) to \(new)")
        }
    }

    /// Changing tab keeps the window's top edge where it is and never runs off the screen.
    func testTheSettingsWindowKeepsItsTopEdgeWhenItChangesHeight() {
        let screen = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let current = CGRect(x: 300, y: 200, width: 680, height: 600)
        let cases: [(String, CGFloat, CGRect?, CGRect)] = [
            ("shorter", 450, screen, CGRect(x: 300, y: 350, width: 680, height: 450)),
            ("taller", 760, screen, CGRect(x: 300, y: 40, width: 680, height: 760)),
            ("taller than the screen", 2000, screen, CGRect(x: 300, y: 40, width: 680, height: 860)),
            ("no screen known", 450, nil, CGRect(x: 300, y: 350, width: 680, height: 450))
        ]
        for (name, height, visible, expected) in cases {
            XCTAssertEqual(SettingsWindowFit.frame(current: current, height: height, visible: visible), expected, name)
        }
        XCTAssertNil(SettingsTab.rules.fittedWindowHeight, "Rules keeps the height the person chose")
    }
}
