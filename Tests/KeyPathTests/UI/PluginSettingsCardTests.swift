import AppKit
@testable import KeyPathAppKit
import KeyPathPluginKit
import SwiftUI
import XCTest

@MainActor
final class PluginSettingsCardTests: XCTestCase {
    /// The usage card was squeezed until its heading and links fell outside it.
    func testPluginSettingsGetTheHeightTheyNeed() {
        let page = NSHostingView(rootView: VStack(spacing: 0) {
            InstalledPluginCard(plugin: TallPlugin())
            Color.clear.frame(height: 40)
        }.frame(width: 400))
        XCTAssertEqual(page.fittingSize.height, 160, accuracy: 1)
    }
}

private final class TallPlugin: NSObject, KeyPathPlugin {
    static let identifier = "test.tall-plugin"
    static let displayName = "Tall"

    func makeSettingsViewController() -> NSViewController {
        MainActor.assumeIsolated { NSHostingController(rootView: Color.red.frame(height: 120)) }
    }

    func activate() {}
}
