@testable import KeyPathAppKit
import KeyPathRulesCore
import SwiftUI
import XCTest

/// `.equatable()` skips keys that compare equal, so an input left out of `==`
/// would leave a key showing old information.
@MainActor
final class OverlayKeycapViewEquatableTests: XCTestCase {
    func testEveryInputThatChangesAKeyRedrawsIt() throws {
        let keys = PhysicalLayout.macBookUS.keys
        let key = try XCTUnwrap(keys.first)
        let base = OverlayKeycapView(key: key, baseLabel: "a", isPressed: false, scale: 1)
        XCTAssertEqual(base, OverlayKeycapView(key: key, baseLabel: "a", isPressed: false, scale: 1))

        func with(_ change: (inout OverlayKeycapView) -> Void) -> OverlayKeycapView {
            var view = base
            change(&view)
            return view
        }
        let mapping = LauncherMapping(key: "a", action: .openURL("example.com"))
        let colorway = try XCTUnwrap(GMKColorway.all.last)
        let changed: [String: OverlayKeycapView] = try [
            "key": .init(key: XCTUnwrap(keys.last), baseLabel: "a", isPressed: false, scale: 1),
            "baseLabel": .init(key: key, baseLabel: "b", isPressed: false, scale: 1),
            "isPressed": .init(key: key, baseLabel: "a", isPressed: true, scale: 1),
            "scale": .init(key: key, baseLabel: "a", isPressed: false, scale: 2),
            "actionLegendCapacity": with { $0.actionLegendCapacity += 1 },
            "isDarkMode": with { $0.isDarkMode = true },
            "isCapsLockOn": with { $0.isCapsLockOn = true },
            "fadeAmount": with { $0.fadeAmount = 0.5 },
            "currentLayerName": with { $0.currentLayerName = "nav" },
            "isLoadingLayerMap": with { $0.isLoadingLayerMap = true },
            "layerKeyInfo": with { $0.layerKeyInfo = .mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11) },
            "isEmphasized": with { $0.isEmphasized = true },
            "isOneShot": with { $0.isOneShot = true },
            "isCapsWordActive": with { $0.isCapsWordActive = true },
            "holdLabel": with { $0.holdLabel = "⇧" },
            "isHoldActive": with { $0.isHoldActive = true },
            "tapHoldIdleLabel": with { $0.tapHoldIdleLabel = "⎋" },
            "onKeyClick": with { $0.onKeyClick = { _, _ in } },
            "onKeyDoubleClick": with { $0.onKeyDoubleClick = { _, _ in } },
            "onKeyRemap": with { $0.onKeyRemap = { _, _ in } },
            "onKeyReset": with { $0.onKeyReset = { _ in } },
            "isResettable": with { $0.isResettable = true },
            "colorway": with { $0.colorway = colorway },
            "layoutTotalWidth": with { $0.layoutTotalWidth = 20 },
            "useFloatingLabels": with { $0.useFloatingLabels = true },
            "showScoopedHomeRow": with { $0.showScoopedHomeRow = true },
            "isSelected": with { $0.isSelected = true },
            "showsAppliedRemap": with { $0.showsAppliedRemap = true },
            "isHoveredByRule": with { $0.isHoveredByRule = true },
            "isLitByPack": with { $0.isLitByPack = true },
            "isInspectorVisible": with { $0.isInspectorVisible = true },
            "customIcon": with { $0.customIcon = "house" },
            "shiftLabelOverride": with { $0.shiftLabelOverride = "!" },
            "isLauncherMode": with { $0.isLauncherMode = true },
            "launcherMapping": with { $0.launcherMapping = mapping },
            "isKeymapTransitioning": with { $0.isKeymapTransitioning = true },
            "zoneColor": with { $0.zoneColor = .red },
            "zoneSubtitle": with { $0.zoneSubtitle = "⌃" },
            "resolvedFace": with { $0.resolvedFace = OverlayKeyFace(key: key, baseLabel: "a", highlight: .oneShot) }
        ]
        for (name, view) in changed {
            XCTAssertNotEqual(view, base, "\(name) must take part in ==")
        }

        // "_" marks @State and @Environment, which SwiftUI watches by itself.
        // Only tests set `servicesOverride`.
        let inputs = Mirror(reflecting: base).children.compactMap(\.label)
            .filter { !$0.hasPrefix("_") && $0 != "servicesOverride" }
        XCTAssertEqual(Set(inputs), Set(changed.keys), "a new input needs a case here and a line in ==")
    }
}
