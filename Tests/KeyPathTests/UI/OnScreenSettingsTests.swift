@testable import KeyPathAppKit
import KeyPathRulesCore
import SwiftUI
import Testing

@MainActor
struct OnScreenSettingsTests {
    @Test("The two switches cover every saved mode", arguments: ContextHUDDisplayMode.allCases)
    func switchesRoundTrip(mode: ContextHUDDisplayMode) {
        #expect(ContextHUDDisplayMode(keyboard: mode.showsKeyboard, list: mode.showsShortcutList) == mode)
    }

    @Test("The list picture uses the layer's own keys and stays short")
    func previewUsesLayerKeys() throws {
        let codes: [UInt16] = [4, 38, 40, 37, 32, 2, 5, 13]
        let keys = Dictionary(uniqueKeysWithValues: codes.map {
            ($0, LayerKeyInfo.mapped(displayLabel: "x\($0)", outputKey: "a", outputKeyCode: 0))
        })
        let preview = try #require(OnScreenPreview.make(keys: keys, collections: []))
        #expect(preview.keys.count == codes.count)
        #expect(preview.page.rows.count == OnScreenPreview.listRows)
        #expect(preview.page.rows.allSatisfy { $0.section == nil })
    }

    @Test("A layer with nothing to show keeps the sample")
    func emptyLayerHasNoPreview() {
        #expect(OnScreenPreview.make(keys: [4: .transparent(fallbackLabel: "h")], collections: []) == nil)
    }

    /// Each keyboard setting has to change the keyboard, not only be remembered.
    @Test("Every keyboard setting changes how the keyboard looks")
    func settingsChangeTheKeyboard() throws {
        let fixture = try IsolatedPreferenceDefaults()
        let preferences = PreferencesService(leaderDefaults: fixture.defaults, defaults: fixture.defaults)
        var severalActions = LayerKeyInfo.mapped(displayLabel: "A", outputKey: "a", outputKeyCode: 0)
        severalActions.actionLegends = [
            KeycapActionLegend(trigger: .tap, action: .keystroke(key: "a")),
            KeycapActionLegend(trigger: .hold, action: .keystroke(key: "lctl"))
        ]
        func picture(_ layer: String, _ layout: PhysicalLayout) throws -> NSBitmapImageRep {
            let keyboard = OverlayKeyboardView(
                layout: layout, keymap: .qwertyUS, includeKeymapPunctuation: false, pressedKeyCodes: [],
                currentLayerName: layer, layerKeyMap: [0: severalActions]
            )
            .frame(width: 900, height: 340)
            .environment(\.services, ServiceContainer(preferences: preferences))
            let image = try #require(ImageRenderer(content: keyboard).cgImage)
            return NSBitmapImageRep(cgImage: image)
        }
        /// How many points look different. Two drawings of the same keyboard can differ by a shade.
        func difference(_ first: NSBitmapImageRep, _ second: NSBitmapImageRep) -> Int {
            (0 ..< first.pixelsHigh).reduce(0) { total, y in
                total + (0 ..< first.pixelsWide).count { x in
                    let (a, b) = (first.colorAt(x: x, y: y), second.colorAt(x: x, y: y))
                    return abs((a?.brightnessComponent ?? 0) - (b?.brightnessComponent ?? 0)) > 0.1
                }
            }
        }
        let corne = try #require(PhysicalLayout.all.first { $0.id == "corne" })
        // Key labels only differ where the keyboard prints symbols on its keys, as split keyboards do.
        let settings: [(String, String, PhysicalLayout, () -> Void)] = [
            ("Key labels", "base", corne, { preferences.keyLabelStyle = preferences.keyLabelStyle == .text ? .symbols : .text }),
            ("Keys this layer doesn’t use", "nav", .macBookUS, {
                preferences.unmappedLayerKeyStyle = preferences.unmappedLayerKeyStyle == .dimmed ? .baseLayer : .dimmed
            }),
            ("Keys with several actions", "nav", .macBookUS, { preferences.overlayHidesActionLegends.toggle() })
        ]
        for (name, layer, layout, change) in settings {
            let before = try picture(layer, layout)
            #expect(try difference(before, picture(layer, layout)) == 0, "\(name) has no steady picture to compare")
            change()
            #expect(try difference(before, picture(layer, layout)) > 100, "\(name) changed nothing")
        }
    }
}
