@testable import KeyPathAppKit
import KeyPathRulesCore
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
}
