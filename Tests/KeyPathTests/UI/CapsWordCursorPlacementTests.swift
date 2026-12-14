import CoreGraphics
@testable import KeyPathAppKit
import Testing

struct CapsWordCursorPlacementTests {
    private let screen = CGRect(x: 0, y: 20, width: 800, height: 560)
    private let badge = CGSize(width: 90, height: 23)

    @Test func readsCaretsOnlyFromAnotherApplication() {
        #expect(CapsWordCursorIndicator.caretTarget(frontmost: nil, own: 42) == nil)
        #expect(CapsWordCursorIndicator.caretTarget(frontmost: 42, own: 42) == nil)
        #expect(CapsWordCursorIndicator.caretTarget(frontmost: 0, own: 42) == nil)
        #expect(CapsWordCursorIndicator.caretTarget(frontmost: 71, own: 42) == 71)
    }

    @Test func placesBadgeBelowTheCaret() {
        let frame = CapsWordCursorPlacement.frame(
            at: CGRect(x: 120, y: 70, width: 0, height: 18), badge: badge,
            visibleScreens: [screen], primaryScreenTop: 600
        )
        #expect(frame == CGRect(x: 120, y: 473, width: 90, height: 23))
    }

    @Test func flipsAboveAndKeepsRightEdgeOnScreen() {
        let frame = CapsWordCursorPlacement.frame(
            at: CGRect(x: 780, y: 540, width: 1, height: 18), badge: badge,
            visibleScreens: [screen], primaryScreenTop: 600
        )
        #expect(frame == CGRect(x: 710, y: 76, width: 90, height: 23))
    }

    @Test func usesTheDisplayAboveAndLeftOfThePrimaryDisplay() {
        let secondary = CGRect(x: -640, y: 585, width: 640, height: 450)
        let frame = CapsWordCursorPlacement.frame(
            at: CGRect(x: -125, y: -260, width: 0, height: 18), badge: badge,
            visibleScreens: [screen, secondary], primaryScreenTop: 600
        )
        #expect(frame == CGRect(x: -125, y: 803, width: 90, height: 23))
    }

    @Test func suppressesMissingOffscreenAndUnplaceableCarets() {
        for caret in [CGRect.zero, CGRect(x: 200, y: 10, width: 0, height: 5), .null] {
            #expect(CapsWordCursorPlacement.frame(at: caret, badge: badge, visibleScreens: [screen], primaryScreenTop: 600) == nil)
        }
        let shortDisplay = CGRect(x: 0, y: 0, width: 800, height: 30)
        let caret = CGRect(x: 120, y: 578, width: 0, height: 18)
        #expect(CapsWordCursorPlacement.frame(at: caret, badge: badge, visibleScreens: [shortDisplay], primaryScreenTop: 600) == nil)
    }
}
