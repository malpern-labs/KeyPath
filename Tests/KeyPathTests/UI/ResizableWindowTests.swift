import AppKit
@testable import KeyPathAppKit
import XCTest

@MainActor
final class ResizableWindowTests: XCTestCase {
    func testWindowStaysResizableWhenTheStyleIsReset() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        window.contentView?.addSubview(ResizableWindowView())
        XCTAssertTrue(window.styleMask.contains(.resizable))

        window.styleMask = [.titled, .closable]
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }
}
