@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI
import XCTest

/// What a key shows is worked out in one place. These cover the choices that
/// used to live in each keycap: its style, its color and what a layer key draws.
final class OverlayKeyFaceTests: XCTestCase {
    private let h = PhysicalKey(keyCode: 4, label: "h", x: 0, y: 0, width: 1, height: 1)
    private let nav = OverlayKeyFace.Context(layerName: "nav", unmappedStyle: .dimmed)

    func testStyleAndColorFollowTheLayer() {
        let left = LayerKeyInfo.mapped(
            displayLabel: "←", outputKey: "left", outputKeyCode: 123,
            collectionId: RuleCollectionIdentifier.vimNavigation
        )
        let safari = LauncherMapping(key: "h", action: .launchApp(name: "Safari", bundleId: "com.apple.Safari"))
        let cases: [(String, OverlayKeyFace, OverlayKeyFace.Route, OverlayKeyFace.Fill)] = [
            ("base", OverlayKeyFace(key: h, baseLabel: "h"), .base, .alpha),
            ("mapped on a layer", OverlayKeyFace(key: h, baseLabel: "h", info: left, context: nav),
             .layer, .collection(RuleCollectionIdentifier.vimNavigation)),
            ("unmapped, dimmed", OverlayKeyFace(key: h, baseLabel: "h", context: nav), .layer, .dark),
            ("unmapped, base style",
             OverlayKeyFace(key: h, baseLabel: "h", context: .init(layerName: "nav", unmappedStyle: .baseLayer)),
             .base, .alpha),
            ("launcher shortcut",
             OverlayKeyFace(key: h, baseLabel: "h", launcherMapping: safari, context: .init(isLauncherMode: true)),
             .launcher, .launcherMapped),
            ("launcher, no shortcut", OverlayKeyFace(key: h, baseLabel: "h", context: .init(isLauncherMode: true)),
             .launcher, .dark),
            ("pack color wins on a layer",
             OverlayKeyFace(key: h, baseLabel: "h", info: left, zoneColor: .green, context: nav), .layer, .zone(.green)),
            ("one-shot", OverlayKeyFace(key: h, baseLabel: "h", highlight: .oneShot), .base, .oneShot),
        ]
        for (name, face, route, fill) in cases {
            XCTAssertEqual(face.route, route, name)
            XCTAssertEqual(face.restingFill, fill, name)
        }
    }

    func testAPressChangesTheColorAndNothingElse() {
        let plain = OverlayKeyFace(key: h, baseLabel: "h")
        XCTAssertEqual(plain.fill(isPressed: false, isHoldActive: true), .alpha)
        XCTAssertEqual(plain.fill(isPressed: true, isHoldActive: false), .pressed)
        XCTAssertEqual(plain.fill(isPressed: true, isHoldActive: true), .holdActive)
        let zoned = OverlayKeyFace(key: h, baseLabel: "h", zoneColor: .orange)
        XCTAssertEqual(zoned.fill(isPressed: true, isHoldActive: false), .zone(.orange))
    }

    func testALayerKeyDrawsOneThing() {
        func content(_ info: LayerKeyInfo?, icons: Bool = true) -> OverlayKeyFace.LayerContent {
            OverlayKeyFace(key: h, baseLabel: "h", info: info, context: nav)
                .layerContent(hasAppIcon: icons, hasFavicon: icons)
        }
        func glyph(_ info: LayerKeyInfo, icons: Bool = true) -> OverlayKeyFace.Glyph? {
            guard case let .action(glyph, _) = content(info, icons: icons) else { return nil }
            return glyph
        }
        let arrow = LayerKeyInfo.mapped(displayLabel: "←", outputKey: "left", outputKeyCode: 123)
        XCTAssertEqual(content(arrow), .action(.arrow("←"), cornerOpacity: nil))
        XCTAssertEqual(glyph(.appLaunch(appIdentifier: "com.apple.Safari")), .appIcon)
        XCTAssertEqual(glyph(.webURL(url: "example.com")), .favicon)
        // An icon that has not loaded gives way to the key's label, never to another key's icon.
        let unloaded = glyph(.appLaunch(appIdentifier: "com.apple.Safari"), icons: false)
        XCTAssertNotNil(unloaded)
        XCTAssertNotEqual(unloaded, .appIcon)
        XCTAssertNotEqual(unloaded, .favicon)
        XCTAssertEqual(content(nil), .unmapped)
    }
}
