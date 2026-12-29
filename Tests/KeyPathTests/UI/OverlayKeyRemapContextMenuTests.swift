@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import XCTest

/// Right-click "Remap…" on an overlay key opens the mapper for that key, with the
/// drawer open or closed. A closed drawer receives the key as a pending selection.
@MainActor
final class OverlayKeyRemapContextMenuTests: XCTestCase {
    override func tearDown() async throws {
        MapperDrawerSelectionRequest.shared.pending = nil
        try await super.tearDown()
    }

    func testReopeningInspectorKeepsOnlyTheIncomingPreset() {
        let request = MapperDrawerSelectionRequest(center: NotificationCenter())
        request.deliver(["inputKey": "z", "layer": "nav"]) { request.drawerClosed() }
        XCTAssertEqual(request.take()?["layer"] as? String, "nav")
        request.deliver(["inputKey": "a"]) {}
        request.drawerClosed()
        XCTAssertNil(request.take())
    }

    func testResetExcludesKeysWithDeviceOverrides() {
        var scoped = rule("z")
        scoped.deviceOverrides = [DeviceKeyOverride(deviceHash: "test", output: .keystroke(key: "b"), behavior: nil)]
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(input: "z", layer: "base", in: [scoped]))
        XCTAssertFalse(LiveKeyboardOverlayController.resettableInputs(in: [scoped], layer: "base").contains("z"))
    }

    func testKeyboardClickCarriesActiveAppScope() {
        let key = PhysicalKey(keyCode: 3, label: "f", x: 0, y: 0, width: 1, height: 1)
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.editor"
        info.overrideAppName = "Editor"
        let payload = LiveKeyboardOverlayController.shared.mapperSelection(key: key, layerInfo: info)
        XCTAssertEqual(payload["appBundleId"] as? String, "test.editor")
        XCTAssertEqual(payload["appDisplayName"] as? String, "Editor")
    }

    func testCapturedPunctuationPresetsSelectTheirPhysicalKeys() {
        let cases: [String: UInt16] = [
            ",": 43,
            ".": 47,
            "/": 44,
            "[": 33,
            "]": 30,
            "'": 39,
            "min": 27,
            "eql": 24,
            "kp1": 83,
            "f20": 90,
            "kprt": 76,
            "nlck": 71,
            "kp+": 69,
            "kp9": 92,
            "forwarddelete": 117
        ]
        for (name, code) in cases {
            XCTAssertEqual(KeyboardVisualizationViewModel.kanataNameToKeyCode(name), code, name)
            XCTAssertEqual(MapperDrawerSelectionRequest.preset(rule(name))?["keyCode"] as? UInt16, code, name)
            let app = MapperDrawerSelectionRequest.appPreset(input: name, output: "b", bundleID: "test.editor", name: "Editor")
            XCTAssertEqual(app?["keyCode"] as? UInt16, code, name)
        }
    }

    func testPendingSelectionIsConsumedOnce() {
        let request = MapperDrawerSelectionRequest(center: NotificationCenter())
        request.pending = ["keyCode": UInt16(57), "inputKey": "caps", "outputKey": "esc"]
        let first = request.take()
        XCTAssertEqual(first?["inputKey"] as? String, "caps")
        XCTAssertNil(request.take(), "A consumed selection must not reselect on the next drawer open")
    }

    func testMatchingOnlyTheSavedRuleDoesNotTargetItsReplacement() {
        let old = rule("z", layer: .navigation)
        let replacement = rule("z", layer: .navigation)
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(
            input: "z", layer: old.targetLayer.kanataName, in: [replacement], matching: old.id
        ))
    }

    func testReversingCloseDeliversToAlreadyMountedEditor() {
        let center = NotificationCenter()
        let request = MapperDrawerSelectionRequest(center: center)
        let state = LiveKeyboardOverlayUIState()
        state.isInspectorClosing = true
        let token = center.addObserver(forName: .mapperDrawerKeySelected, object: nil, queue: nil) { note in
            let input = note.userInfo?["inputKey"] as? String
            MainActor.assumeIsolated {
                XCTAssertFalse(state.isInspectorClosing)
                XCTAssertEqual(input, "z")
                _ = request.take()
            }
        }
        defer { center.removeObserver(token) }
        request.deliver(["inputKey": "z"]) { state.isInspectorClosing = false }
        XCTAssertNil(request.take())
    }

    func testRightClickSelectionMatchesLeftClickPayload() {
        let controller = LiveKeyboardOverlayController.shared
        let key = PhysicalKey(keyCode: 57, label: "caps", x: 0, y: 0, width: 1, height: 1)
        let layerInfo = LayerKeyInfo.mapped(displayLabel: "✦", outputKey: "esc", outputKeyCode: nil)
        let payload = controller.mapperSelection(key: key, layerInfo: layerInfo)
        XCTAssertEqual(payload["keyCode"] as? UInt16, 57)
        XCTAssertEqual(payload["inputKey"] as? String, OverlayKeyboardView.keyCodeToKanataName(57))
        XCTAssertEqual(payload["outputKey"] as? String, "esc")
        XCTAssertEqual(payload["displayLabel"] as? String, "✦")
    }

    func testRemapWithoutMapperOrOnDrawerKeyLeavesNoPendingSelection() {
        let controller = LiveKeyboardOverlayController.shared
        let drawerKey = PhysicalKey(keyCode: 0xFFFF, label: "🔒", x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(drawerKey.layoutRole, .touchId)
        controller.openMapper(for: drawerKey, layerInfo: nil)
        XCTAssertNil(MapperDrawerSelectionRequest.shared.pending)
    }

    // MARK: - Reset to Default

    private func rule(_ input: String, layer: RuleCollectionLayer = .base, pack: String? = nil) -> CustomRule {
        CustomRule(input: input, action: .keystroke(key: "esc"), targetLayer: layer, packSource: pack)
    }

    func testResetOffersOnlyTheUsersRuleOnTheCurrentLayer() {
        let mine = rule("A")
        let rules = [rule("a", layer: .navigation), rule("a", pack: "home-row-mods"), mine]
        XCTAssertEqual(LiveKeyboardOverlayController.resettableRule(input: "a", layer: "base", in: rules)?.id, mine.id)
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(input: "b", layer: "base", in: rules))
    }

    func testPackRulesAndOtherLayersAreNeverResettable() {
        let rules = [rule("caps", pack: "caps-lock-remap"), rule("j", layer: .navigation)]
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(input: "caps", layer: "base", in: rules))
        XCTAssertNil(LiveKeyboardOverlayController.resettableRule(input: "j", layer: "base", in: rules))
        XCTAssertEqual(LiveKeyboardOverlayController.resettableInputs(in: rules, layer: "nav"), ["j"])
        XCTAssertEqual(LiveKeyboardOverlayController.resettableInputs(in: rules, layer: "base"), [])
    }
}
