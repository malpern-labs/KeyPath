@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class OverlayInspectorPanelLayoutTests: XCTestCase {
    func testMapperShortcutWinsOverSavedRulesWhenDrawerOpens() {
        XCTAssertEqual(InspectorSection.opening(requested: .mapper, mapperAvailable: true, hasCustomRules: true), .mapper)
    }

    func testOrdinaryDrawerAndUnavailableMapperKeepTheirDefaults() {
        XCTAssertEqual(InspectorSection.opening(requested: .customRules, mapperAvailable: true, hasCustomRules: false), .mapper)
        XCTAssertEqual(InspectorSection.opening(requested: nil, mapperAvailable: true, hasCustomRules: true), .customRules)
        XCTAssertEqual(InspectorSection.opening(requested: nil, mapperAvailable: true, hasCustomRules: false), .mapper)
        XCTAssertEqual(InspectorSection.opening(requested: .mapper, mapperAvailable: false, hasCustomRules: true), .customRules)
        XCTAssertEqual(InspectorSection.opening(requested: .mapper, mapperAvailable: false, hasCustomRules: false, launcherEnabled: true), .launchers)
        XCTAssertEqual(InspectorSection.opening(requested: .mapper, mapperAvailable: false, hasCustomRules: false), .keyboard)
        XCTAssertEqual(InspectorSection.opening(requested: .launchers, mapperAvailable: true, hasCustomRules: true), .customRules)
        XCTAssertEqual(InspectorSection.opening(requested: .history, mapperAvailable: true, hasCustomRules: false), .history)
    }

    func testReturningFromSettingsRespectsExplicitDestinationOrOpensMapper() {
        XCTAssertEqual(InspectorSection.opening(
            requested: nil, mapperAvailable: true, hasCustomRules: true, returningFromSettings: true
        ), .mapper)
        XCTAssertEqual(InspectorSection.opening(
            requested: .layout, mapperAvailable: true, hasCustomRules: true, returningFromSettings: true
        ), .layout)
    }

    func testColdDrawerWaitsForRulesButShortcutDoesNot() {
        let state = LiveKeyboardOverlayUIState()
        state.inspectorOpening = .init(section: nil)
        XCTAssertNil(state.readyOpening(rulesLoaded: false, mapperAvailable: true))
        XCTAssertNotNil(state.readyOpening(rulesLoaded: true, mapperAvailable: true))
        state.inspectorOpening = .init(section: .mapper)
        XCTAssertEqual(state.readyOpening(rulesLoaded: false, mapperAvailable: true)?.section, .mapper)
        XCTAssertNil(state.readyOpening(rulesLoaded: false, mapperAvailable: false))
        state.inspectorOpening = .init(section: .customRules)
        XCTAssertNil(state.readyOpening(rulesLoaded: false, mapperAvailable: true))
        state.inspectorOpening = .init(section: .layout)
        XCTAssertEqual(state.readyOpening(rulesLoaded: false, mapperAvailable: true)?.section, .layout)
        state.inspectorOpening = nil
        XCTAssertNil(state.readyOpening(rulesLoaded: true, mapperAvailable: true))
    }

    func testContextMenuRemapSupersedesPendingDefault() {
        let state = LiveKeyboardOverlayUIState()
        XCTAssertFalse(state.prepareMapperForKey())
        state.isInspectorAnimating = true
        state.inspectorOpening = .init(section: nil)
        XCTAssertTrue(state.prepareMapperForKey())
        XCTAssertEqual(state.readyOpening(rulesLoaded: true, mapperAvailable: true)?.section, .mapper)
        state.isInspectorClosing = true
        XCTAssertFalse(state.prepareMapperForKey())
    }

    func testVisibleDrawerPreservesUserActionsAcrossStartup() {
        let state = LiveKeyboardOverlayUIState()
        XCTAssertTrue(state.shouldResetShelfOnAppear(.layout))
        state.isInspectorAnimating = true
        XCTAssertFalse(state.shouldResetShelfOnAppear(.layout))
        state.inspectorOpening = .init(section: nil)
        XCTAssertTrue(state.prepareKeyClick())
        XCTAssertNil(state.readyOpening(rulesLoaded: true, mapperAvailable: true))
    }

    func testRulePresetTargetsOnlyTheRequestedKeyAndLayer() throws {
        let a = CustomRule(input: "a", action: .keystroke(key: "left"))
        let z = CustomRule(input: "z", action: .keystroke(key: "right"))
        let nav = CustomRule(input: "z", action: .keystroke(key: "f8"), targetLayer: .navigation)
        let payload = try XCTUnwrap(MapperDrawerSelectionRequest.preset(nav))
        let code = try XCTUnwrap(payload["keyCode"] as? UInt16)
        XCTAssertEqual(code, 6)
        XCTAssertEqual(payload["ruleID"] as? UUID, nav.id)
        let target = LiveKeyboardOverlayController.resettableRule(
            input: OverlayKeyboardView.keyCodeToKanataName(code),
            layer: payload["layer"] as? String ?? "base", in: [a, z, nav]
        )
        XCTAssertEqual(target?.id, nav.id)
        XCTAssertNil(MapperDrawerSelectionRequest.preset(CustomRule(input: "unknown-input", action: .keystroke(key: "b"))))
    }

    func testExpandedFrameKeepsOriginWhenNoOverflow() {
        let baseFrame = NSRect(x: 100, y: 50, width: 300, height: 200)
        let frame = InspectorPanelLayout.expandedFrame(
            baseFrame: baseFrame,
            inspectorWidth: 240,
            maxVisibleX: 1000
        )

        XCTAssertEqual(frame.origin.x, 100)
        XCTAssertEqual(frame.origin.y, 50)
        XCTAssertEqual(frame.size.width, 540)
        XCTAssertEqual(frame.size.height, 200)
    }

    func testExpandedFrameSlidesLeftOnOverflow() {
        let baseFrame = NSRect(x: 600, y: 20, width: 300, height: 180)
        let frame = InspectorPanelLayout.expandedFrame(
            baseFrame: baseFrame,
            inspectorWidth: 240,
            maxVisibleX: 1000
        )

        XCTAssertEqual(frame.origin.x, 460)
        XCTAssertEqual(frame.size.width, 540)
        XCTAssertEqual(frame.size.height, 180)
        XCTAssertEqual(frame.maxX, 1000)
    }

    func testCollapsedFrameReducesWidthByInspectorSize() {
        let expandedFrame = NSRect(x: 100, y: 50, width: 540, height: 200)
        let frame = InspectorPanelLayout.collapsedFrame(
            expandedFrame: expandedFrame,
            inspectorWidth: 240
        )

        XCTAssertEqual(frame.origin.x, 100)
        XCTAssertEqual(frame.size.width, 300)
        XCTAssertEqual(frame.size.height, 200)
    }
}
