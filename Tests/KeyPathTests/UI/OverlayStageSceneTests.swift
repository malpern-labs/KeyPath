import AppKit
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import XCTest

/// The Metal keyboard is fed from the same per-key answer as the SwiftUI keycaps.
@MainActor
final class OverlayStageSceneTests: XCTestCase {
    func testTheMetalSceneCarriesWhatEachKeyShows() throws {
        let icon = NSImage(size: NSSize(width: 4, height: 4))
        var faces = OverlayKeyFaceSource(layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false)
        func stage() -> OverlayStageScene {
            OverlayStageScene.make(
                faces: faces, colorway: .default,
                displayMode: KeyboardStageDisplayMode(reduceMotion: false, reduceTransparency: false, increaseContrast: false),
                appIcon: { $0 == "com.apple.Safari" ? icon : nil }
            )
        }
        func key(_ keyCode: UInt16, in stage: OverlayStageScene) throws -> KeyboardStageKey {
            try XCTUnwrap(stage.scene.keys.first { $0.keyCode == keyCode })
        }

        let base = stage()
        XCTAssertEqual(base.scene.keys.count, PhysicalLayout.macBookUS.keys.count)
        XCTAssertEqual(try key(0, in: base).legend.primary, "A")
        XCTAssertNil(try key(0, in: base).tint, "a plain key keeps the keyboard's own material")
        XCTAssertTrue(base.glyphs.isEmpty)
        // Over the limit, Metal gives up and SwiftUI draws the keyboard instead.
        // A layer switch shows the old and new label of a key at once.
        XCTAssertLessThanOrEqual(
            Set(base.scene.keys.map(\.legend.primary)).count * 3 / 2, KeyboardStageLegendAtlasLayout.capacity,
            "every label of a full keyboard must fit the Metal label sheet"
        )

        faces.context = .init(layerName: "nav", unmappedStyle: .dimmed)
        faces.layerKeyMap = [
            4: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: 123,
                       collectionId: RuleCollectionIdentifier.vimNavigation),
            1: .appLaunch(appIdentifier: "com.apple.Safari"),
            2: .appLaunch(appIdentifier: "com.example.missing")
        ]
        let nav = stage()
        XCTAssertEqual(try key(4, in: nav).legend.primary, "←")
        XCTAssertNotNil(try key(4, in: nav).tint, "a mapped key carries its rule's color")
        XCTAssertEqual(try key(0, in: nav).role, .dimmed, "a key the layer leaves alone is quiet")
        let safari = try key(1, in: nav)
        XCTAssertEqual(safari.legend.primary, "", "an icon replaces the text")
        XCTAssertEqual(nav.glyphs.map(\.id), [safari.id])
        XCTAssertFalse(try key(2, in: nav).legend.primary.isEmpty, "an app with no icon still says what it is")
    }

    /// The backlit look is one switch: black caps for every plain key, the
    /// backlight's color around them, and nothing changes while it is off or
    /// in light mode. A faded key carries its strength to Metal too.
    func testTheMacBookBacklightLook() throws {
        func palette(_ appearance: KeyboardStageDisplayMode.Appearance, backlit: Bool) -> KeyboardStagePalette {
            var mode = KeyboardStageDisplayMode(
                appearance: appearance, reduceMotion: false, reduceTransparency: false, increaseContrast: false
            )
            mode.backlit = backlit
            return KeyboardStagePalette(displayMode: mode)
        }
        let lit = palette(.dark, backlit: true)
        XCTAssertEqual(lit.style(for: .standard).fill, lit.style(for: .modifier).fill, "one black for every plain key")
        XCTAssertEqual(lit.style(for: .standard).glow, KeyboardStagePalette.backlight)
        XCTAssertLessThan(lit.style(for: .standard).fill.luminance, 0.05)
        for role in [KeyboardStageKeyRole.standard, .modifier, .dimmed, .deck, .next] {
            XCTAssertEqual(
                palette(.light, backlit: true).style(for: role), palette(.light, backlit: false).style(for: role),
                "light mode has no backlight"
            )
        }
        XCTAssertEqual(lit.style(for: .next), palette(.dark, backlit: false).style(for: .next), "meaning keeps its color")

        var faces = OverlayKeyFaceSource(layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false)
        faces.context = .init(layerName: "nav", unmappedStyle: .faded)
        faces.layerKeyMap = [4: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: 123,
                                        collectionId: RuleCollectionIdentifier.vimNavigation)]
        for (appearance, strength) in [(KeyboardStageDisplayMode.Appearance.light, Float(0.75)), (.dark, Float(0.30))] {
            let stage = OverlayStageScene.make(
                faces: faces, colorway: .default,
                displayMode: KeyboardStageDisplayMode(
                    appearance: appearance, reduceMotion: false, reduceTransparency: false, increaseContrast: false
                ),
                appIcon: { _ in nil }
            )
            let used = try XCTUnwrap(stage.scene.keys.first { $0.keyCode == 4 })
            let unused = try XCTUnwrap(stage.scene.keys.first { $0.keyCode == 0 })
            XCTAssertEqual(used.opacity, 0.95, accuracy: 0.001)
            XCTAssertEqual(unused.opacity, 0.95 * strength, accuracy: 0.001)
        }
    }
}
