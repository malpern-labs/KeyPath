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
    func settingsChangeTheKeyboard() async throws {
        let fixture = try IsolatedPreferenceDefaults()
        let preferences = PreferencesService(leaderDefaults: fixture.defaults, defaults: fixture.defaults)
        var severalActions = LayerKeyInfo.mapped(displayLabel: "A", outputKey: "a", outputKeyCode: 0)
        severalActions.actionLegends = [
            KeycapActionLegend(trigger: .tap, action: .keystroke(key: "a")),
            KeycapActionLegend(trigger: .hold, action: .keystroke(key: "lctl"))
        ]
        /// Gray and small: these tests share the main thread, so a slow one starves the others.
        func picture(_ layer: String, _ layout: PhysicalLayout) async throws -> [UInt8] {
            await Task.yield()
            let keyboard = OverlayKeyboardView(
                layout: layout, keymap: .qwertyUS, includeKeymapPunctuation: false, pressedKeyCodes: [],
                currentLayerName: layer, layerKeyMap: [0: severalActions]
            )
            .frame(width: 900, height: 340)
            .environment(\.services, ServiceContainer(preferences: preferences))
            let image = try #require(ImageRenderer(content: keyboard).cgImage)
            var gray = [UInt8](repeating: 0, count: 900 * 340)
            try gray.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(
                    data: bytes.baseAddress, width: 900, height: 340, bitsPerComponent: 8, bytesPerRow: 900,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 900, height: 340))
            }
            return gray
        }
        /// How many points look different. Two drawings of the same keyboard can differ by a shade.
        func difference(_ first: [UInt8], _ second: [UInt8]) async -> Int {
            await Task.detached { zip(first, second).count { abs(Int($0) - Int($1)) > 25 } }.value
        }
        let corne = try #require(PhysicalLayout.all.first { $0.id == "corne" })
        let iso = try #require(PhysicalLayout.all.first { $0.id == "macbook-iso" })
        let settings: [(String, String, PhysicalLayout, () -> Void)] = [
            ("Symbols on a US MacBook", "base", .macBookUS, { preferences.keyLabelStyle = .symbols }),
            ("Words on a split keyboard", "base", corne, { preferences.keyLabelStyle = .text }),
            ("Symbols on a European MacBook", "base", iso, { preferences.keyLabelStyle = .symbols }),
            ("Keys this layer doesn’t use", "nav", .macBookUS, {
                preferences.unmappedLayerKeyStyle = preferences.unmappedLayerKeyStyle == .dimmed ? .baseLayer : .dimmed
            }),
            ("Keys with several actions", "nav", .macBookUS, { preferences.overlayHidesActionLegends.toggle() })
        ]
        #expect(PhysicalLayout.all.flatMap(\.keys).allSatisfy { $0.keyCode != 49 || $0.label != "?" }, "The space bar is blank")
        for layout in PhysicalLayout.all {
            let words: KeyLabelStyle? = layout.id == PhysicalLayout.macBookUS.id ? .text : nil
            #expect(KeyLabelStyle.automatic.resolved(for: layout.id) == words, "Only the US MacBook starts with words: \(layout.id)")
        }
        for (name, layer, layout, change) in settings {
            let before = try await picture(layer, layout)
            #expect(try await difference(before, picture(layer, layout)) == 0, "\(name) has no steady picture to compare")
            change()
            #expect(try await difference(before, picture(layer, layout)) > 100, "\(name) changed nothing")
        }
    }
}
