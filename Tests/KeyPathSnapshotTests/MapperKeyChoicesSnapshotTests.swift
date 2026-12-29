@testable import KeyPathAppKit
import SwiftUI
import XCTest

final class MapperKeyChoicesSnapshotTests: ScreenshotTestCase {
    func testPlainKey() {
        let view = MapperKeyChoices(
            key: "F", source: nil,
            behaviors: MapperBehaviorRows(tap: "F", hold: "", doubleTap: "", tripleTap: "", selected: .tap),
            canTurnOff: false,
            choose: { _ in }
        )
        assertScreenshot(of: view.padding(.horizontal, 12).frame(maxHeight: .infinity, alignment: .top).background(.background), size: CGSize(width: 240, height: 320), named: "plain")
    }

    func testTapAndHold() {
        let view = MapperKeyChoices(
            key: "Z", source: "Custom rule",
            behaviors: MapperBehaviorRows(tap: "Z", hold: "Left Option", doubleTap: "", tripleTap: "", selected: .tap),
            canTurnOff: true, reset: {},
            choose: { _ in }
        )
        assertScreenshot(
            of: view.padding(.horizontal, 12).frame(maxHeight: .infinity, alignment: .top).background(.background),
            size: CGSize(width: 240, height: 320),
            named: "tap-hold",
            colorScheme: .dark
        )
    }
}
