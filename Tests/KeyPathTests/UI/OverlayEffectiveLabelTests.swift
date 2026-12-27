@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import XCTest

final class OverlayEffectiveLabelTests: XCTestCase {
    // MARK: - effectiveLabel Priority Chain

    func testHoldLabelTakesPriorityWhenPressed() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: true,
            holdLabel: "✦",
            layerKeyInfo: .mapped(displayLabel: "a", outputKey: "a", outputKeyCode: nil)
        )
        XCTAssertEqual(view.effectiveLabel, "✦")
    }

    func testHoldLabelIgnoredWhenNotPressed() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            holdLabel: "✦",
            layerKeyInfo: .mapped(displayLabel: "b", outputKey: "b", outputKeyCode: nil)
        )
        XCTAssertNotEqual(view.effectiveLabel, "✦")
    }

    func testTapHoldIdleLabelShownOnBaseLayerWhenNotPressed() {
        let view = makeKeycapState(
            baseLabel: "⇪",
            isPressed: false,
            tapHoldIdleLabel: "⎋",
            currentLayerName: "base",
            layerKeyInfo: .mapped(displayLabel: "✦", outputKey: "lctl", outputKeyCode: nil)
        )
        XCTAssertEqual(view.effectiveLabel, "⎋")

        // A tap label that only repeats the key's own letter adds nothing, so the hold shows.
        let repeated = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            tapHoldIdleLabel: "a",
            currentLayerName: "base",
            layerKeyInfo: .mapped(displayLabel: "✦", outputKey: "lctl", outputKeyCode: nil)
        )
        XCTAssertEqual(repeated.effectiveLabel, "✦")
    }

    func testTapHoldIdleLabelHiddenOnNonBaseLayer() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            tapHoldIdleLabel: "a",
            currentLayerName: "nav",
            layerKeyInfo: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: nil)
        )
        XCTAssertEqual(view.effectiveLabel, "←")
    }

    func testDisplayLabelUsedWhenNoHoldOrIdleLabel() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            layerKeyInfo: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: nil)
        )
        XCTAssertEqual(view.effectiveLabel, "←")
    }

    func testBaseLabelFallbackWhenNoLayerKeyInfo() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            layerKeyInfo: nil
        )
        XCTAssertEqual(view.effectiveLabel, "a")
    }

    func testEmptyDisplayLabelFallsBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            layerKeyInfo: LayerKeyInfo(
                displayLabel: "",
                outputKey: nil,
                outputKeyCode: nil,
                isTransparent: false,
                isLayerSwitch: false
            )
        )
        XCTAssertEqual(view.effectiveLabel, "a")
    }

    func testTransparentKeyUsesBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "q",
            isPressed: false,
            layerKeyInfo: LayerKeyInfo(
                displayLabel: "q",
                outputKey: "q",
                outputKeyCode: nil,
                isTransparent: true,
                isLayerSwitch: false
            )
        )
        XCTAssertEqual(view.shouldUseBaseLabel, true)
    }

    func testLayerSwitchKeyDoesNotFallBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            layerKeyInfo: LayerKeyInfo(
                displayLabel: "NAV",
                outputKey: nil,
                outputKeyCode: nil,
                isTransparent: false,
                isLayerSwitch: true
            )
        )
        XCTAssertEqual(view.shouldUseBaseLabel, false)
        XCTAssertEqual(view.effectiveLabel, "NAV")
    }

    func testAppLaunchMappingDoesNotFallBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "s",
            isPressed: false,
            layerKeyInfo: LayerKeyInfo(
                displayLabel: "Safari",
                outputKey: nil,
                outputKeyCode: nil,
                isTransparent: false,
                isLayerSwitch: false,
                appLaunchIdentifier: "com.apple.Safari"
            )
        )
        XCTAssertEqual(view.shouldUseBaseLabel, false)
    }

    func testSystemActionDoesNotFallBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "d",
            isPressed: false,
            layerKeyInfo: LayerKeyInfo(
                displayLabel: "🔍",
                outputKey: nil,
                outputKeyCode: nil,
                isTransparent: false,
                isLayerSwitch: false,
                systemActionIdentifier: "spotlight"
            )
        )
        XCTAssertEqual(view.shouldUseBaseLabel, false)
    }

    func testIdentityMappingFallsBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            keyCode: 0, // key code for 'a'
            layerKeyInfo: .mapped(displayLabel: "a", outputKey: "a", outputKeyCode: nil)
        )
        XCTAssertEqual(view.shouldUseBaseLabel, true)
    }

    func testHyperMappingDoesNotFallBackToBaseLabel() {
        let view = makeKeycapState(
            baseLabel: "a",
            isPressed: false,
            keyCode: 0,
            layerKeyInfo: .mapped(displayLabel: "✦", outputKey: "lctl", outputKeyCode: nil)
        )
        XCTAssertEqual(view.shouldUseBaseLabel, false)
        XCTAssertEqual(view.effectiveLabel, "✦")
    }

    // MARK: - Helpers

    private func makeKeycapState(
        baseLabel: String,
        isPressed: Bool,
        holdLabel: String? = nil,
        tapHoldIdleLabel: String? = nil,
        currentLayerName: String = "base",
        keyCode: UInt16 = 0,
        layerKeyInfo: LayerKeyInfo?
    ) -> KeycapState {
        KeycapState(
            face: OverlayKeyFace(
                key: PhysicalKey(keyCode: keyCode, label: "", x: 0, y: 0, width: 1, height: 1),
                baseLabel: baseLabel,
                info: layerKeyInfo,
                tapHoldIdleLabel: tapHoldIdleLabel,
                context: .init(layerName: currentLayerName)
            ),
            isPressed: isPressed,
            holdLabel: holdLabel
        )
    }
}

/// The app's own label rules for one key in one state.
private struct KeycapState {
    let face: OverlayKeyFace
    let isPressed: Bool
    let holdLabel: String?

    var effectiveLabel: String {
        face.label(isPressed: isPressed, holdLabel: holdLabel)
    }

    var shouldUseBaseLabel: Bool {
        face.shouldUseBaseLabel
    }
}
