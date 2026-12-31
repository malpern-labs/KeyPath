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

    /// Holding a layer, a key it doesn't use shows what it does on Base, drawn as unused.
    @MainActor func testAnUnusedKeyShowsItsBaseRule() {
        var info = LayerKeyInfo(displayLabel: "h", outputKey: "h", outputKeyCode: 4, isTransparent: true, isLayerSwitch: false)
        info.baseRule = [.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)]
        var source = OverlayKeyFaceSource(layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false)
        source.layerKeyMap = [4: info]
        source.context = .init(layerName: "nav", unmappedStyle: .faded)
        let face = source.face(for: h)
        XCTAssertEqual(face.label(isPressed: false, holdLabel: nil), "B")
        XCTAssertTrue(face.isVisuallyUnmapped)
        XCTAssertFalse(face.hasLayerMapping)
        XCTAssertEqual(face.restingOpacity(isDarkMode: true), 0.3)

        // Clicking it to edit still says this layer has nothing on the key.
        var keyboard = OverlayKeyboardView(layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false)
        keyboard.layerKeyMap = [4: info]
        var clicked: LayerKeyInfo?
        keyboard.reportingThisLayer { clicked = $1 }?(h, info.shown)
        XCTAssertEqual(clicked, info)
    }

    func testPrototypeLooksForUnusedKeys() {
        let cases: [(UnmappedLayerKeyStyle, OverlayKeyFace.Route, OverlayKeyFace.Fill, Double)] = [
            (.baseLayer, .base, .alpha, 1),
            (.faded, .base, .alpha, 0.3),
            (.dimmed, .layer, .dark, 1),
            (.outlined, .layer, .outline, 1),
            (.blank, .layer, .dark, 1),
        ]
        let left = LayerKeyInfo.mapped(
            displayLabel: "←", outputKey: "left", outputKeyCode: 123,
            collectionId: RuleCollectionIdentifier.vimNavigation
        )
        for (style, route, fill, opacity) in cases {
            let context = OverlayKeyFace.Context(layerName: "nav", unmappedStyle: style)
            let unused = OverlayKeyFace(key: h, baseLabel: "h", context: context)
            XCTAssertEqual(unused.route, route, "\(style)")
            XCTAssertEqual(unused.restingFill, fill, "\(style)")
            XCTAssertEqual(unused.restingOpacity(isDarkMode: true), opacity, "\(style)")
            XCTAssertEqual(unused.restingOpacity(isDarkMode: false), style == .faded ? 0.75 : 1)
            // A key the layer uses, and every key on the base layer, never changes.
            let used = OverlayKeyFace(key: h, baseLabel: "h", info: left, context: context)
            XCTAssertEqual(used.restingFill, .collection(RuleCollectionIdentifier.vimNavigation), "\(style)")
            XCTAssertEqual(used.restingOpacity(isDarkMode: true), 1, "\(style)")
            let base = OverlayKeyFace(key: h, baseLabel: "h", context: .init(unmappedStyle: style))
            XCTAssertEqual(base.restingFill, .alpha, "\(style)")
            XCTAssertEqual(base.restingOpacity(isDarkMode: true), 1, "\(style)")
        }
    }

    func testCornerLetterPutsTheKeysLetterInTheCornerAtOneStrength() {
        let w = PhysicalKey(keyCode: 13, label: "w", x: 0, y: 0, width: 1, height: 1)
        func content(_ key: PhysicalKey, _ info: LayerKeyInfo, _ style: LayerKeyLabelStyle) -> OverlayKeyFace.LayerContent {
            let context = OverlayKeyFace.Context(layerName: "nav", unmappedStyle: .dimmed, labelStyle: style)
            return OverlayKeyFace(key: key, baseLabel: key.label, info: info, context: context)
                .layerContent(hasAppIcon: false, hasFavicon: false)
        }
        let arrow = LayerKeyInfo.mapped(displayLabel: "←", outputKey: "left", outputKeyCode: 123)
        let opensWindow = LayerKeyInfo.layerSwitch(displayLabel: "w", collectionId: RuleCollectionIdentifier.windowSnapping)
        let corner = OverlayKeyFace.cornerOpacity
        XCTAssertEqual(content(h, arrow, .today), .action(.arrow("←"), cornerOpacity: nil))
        XCTAssertEqual(content(h, arrow, .cornerLetter), .action(.arrow("←"), cornerOpacity: corner))
        XCTAssertEqual(content(w, opensWindow, .today), .navIdentity("W"))
        XCTAssertEqual(content(w, opensWindow, .cornerLetter), .action(.word("Window"), cornerOpacity: corner))
        // Every key that opens a layer shows the same stacked-layers icon.
        XCTAssertEqual(
            content(w, opensWindow, .layerIcon),
            .action(.symbol(OverlayKeyFace.layersIcon), cornerOpacity: corner)
        )
        XCTAssertEqual(content(h, arrow, .layerIcon), .action(.arrow("←"), cornerOpacity: corner))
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
