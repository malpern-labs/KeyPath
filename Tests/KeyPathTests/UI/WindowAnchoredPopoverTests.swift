import AppKit
@testable import KeyPathAppKit
import SwiftUI
@preconcurrency import XCTest

/// The host window clips its popovers, so a popover taller than the window
/// would hide its last rows with no way to scroll to them.
@MainActor
final class WindowAnchoredPopoverTests: KeyPathTestCase {
    @MainActor
    private final class Measured {
        var frame: CGRect = .zero
    }

    private func popoverFrame(hostHeight: CGFloat, pickerWidth: CGFloat = 100) -> CGRect {
        let measured = Measured()
        let root = HStack {
            Spacer()
            Color.clear
                .frame(width: 20, height: 20)
                .windowAnchoredPopover(isPresented: .constant(true)) {
                    Color.red
                        .windowAnchoredPopoverSize(width: pickerWidth, height: 340)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("host")) } action: {
                            measured.frame = $0
                        }
                }
        }
        .frame(width: 400, height: hostHeight)
        .windowAnchoredPopoverHost()
        .coordinateSpace(.named("host"))

        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: 400, height: hostHeight)
        let deadline = Date().addingTimeInterval(5)
        var settled = 0
        while settled < 5, Date() < deadline {
            let before = measured.frame
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            settled = measured.frame.height > 0 && measured.frame == before ? settled + 1 : 0
        }
        return measured.frame
    }

    func testAppPickerFitsANarrowHost() {
        let frame = popoverFrame(hostHeight: 405, pickerWidth: 460)
        XCTAssertEqual(frame.width, 384, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(frame.minX, 8)
        XCTAssertLessThanOrEqual(frame.maxX, 392)
    }

    func testPopoverFitsInsideAShortWindow() {
        let frame = popoverFrame(hostHeight: 285)
        XCTAssertEqual(frame.height, 269, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(frame.minY, 0)
        XCTAssertLessThanOrEqual(frame.maxY, 285)
    }

    func testPopoverKeepsItsHeightInATallWindow() {
        XCTAssertEqual(popoverFrame(hostHeight: 600).height, 340, accuracy: 0.5)
    }
}
