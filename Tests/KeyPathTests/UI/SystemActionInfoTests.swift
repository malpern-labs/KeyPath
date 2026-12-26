@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
import XCTest

final class SystemActionInfoTests: XCTestCase {
    /// Phase 6: with the real bridge every offered action, media included, can
    /// be emitted; without a bridge answer the old consumer-key refusal stands.
    func testDriverlessSupportCoversEveryActionWithTheBridge() throws {
        try SessionBridgeTestFixture.requireAvailable()
        let profile = BackendCapabilityProfile { key in
            KanataHostBridge.sessionOutputKeySupported(
                runtimeHost: SessionBridgeTestFixture.runtimeHost, keyName: key, supportedUsages: SessionKeyMap.sessionOutputUsages
            )
        }
        BackendCapabilityProfile.$testOverride.withValue(profile) {
            XCTAssertEqual(SystemActionInfo.allActions.filter { !$0.isSupportedInDriverlessSession }.map(\.id), [])
            XCTAssertTrue(FunctionKeyMode.media.isSupportedInDriverlessSession)
            XCTAssertTrue(FunctionKeyMode.function.isSupportedInDriverlessSession)
        }
    }

    func testWithoutABridgeAnswerOnlyConsumerMediaOutputsAreRefused() {
        BackendCapabilityProfile.$testOverride.withValue(BackendCapabilityProfile { _ in nil }) {
            let unsupported = Set(SystemActionInfo.allActions.filter { !$0.isSupportedInDriverlessSession }.map(\.id))
            XCTAssertEqual(unsupported, ["play-pause", "next-track", "prev-track", "mute", "volume-up", "volume-down", "brightness-up", "brightness-down"])
            for output in ["home", "end", "del", "spotlight", "M-c"] {
                XCTAssertEqual(SystemActionInfo.find(byOutput: output)?.isSupportedInDriverlessSession, true, output)
            }
            XCTAssertFalse(FunctionKeyMode.media.isSupportedInDriverlessSession)
        }
    }

    @MainActor
    func testUnsupportedActionCannotReplaceMapperSelection() throws {
        try BackendCapabilityProfile.$testOverride.withValue(BackendCapabilityProfile { _ in nil }) {
            let model = MapperViewModel()
            let supported = try XCTUnwrap(SystemActionInfo.find(byOutput: "home"))
            model.selectSystemAction(supported)
            let previousLabel = model.outputLabel
            for action in SystemActionInfo.allActions where !action.isSupportedInDriverlessSession {
                model.selectSystemAction(action)
                XCTAssertEqual(model.selectedSystemAction, supported)
                XCTAssertEqual(model.outputLabel, previousLabel)
                XCTAssertTrue(model.statusIsError)
                XCTAssertEqual(model.statusMessage, SystemActionInfo.driverlessMediaUnavailableReason)
            }
        }
    }

    // MARK: - Lookup by ID

    func testFindByID_spotlight() {
        let result = SystemActionInfo.find(byOutput: "spotlight")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "spotlight")
        XCTAssertEqual(result?.name, "Spotlight")
    }

    func testFindByID_playPause() {
        let result = SystemActionInfo.find(byOutput: "play-pause")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "play-pause")
        XCTAssertTrue(result?.isMediaKey ?? false)
    }

    // MARK: - Lookup by Display Name

    func testFindByName_missionControl() {
        let result = SystemActionInfo.find(byOutput: "Mission Control")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "mission-control")
    }

    func testFindByName_doNotDisturb() {
        let result = SystemActionInfo.find(byOutput: "Do Not Disturb")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "dnd")
    }

    // MARK: - Lookup by Kanata Keycode

    func testFindByKeycode_pp() {
        let result = SystemActionInfo.find(byOutput: "pp")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "play-pause")
        XCTAssertEqual(result?.kanataKeycode, "pp")
    }

    func testFindByKeycode_next() {
        let result = SystemActionInfo.find(byOutput: "next")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "next-track")
    }

    func testFindByKeycode_prev() {
        let result = SystemActionInfo.find(byOutput: "prev")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "prev-track")
    }

    func testFindByKeycode_mute() {
        let result = SystemActionInfo.find(byOutput: "mute")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "mute")
    }

    func testFindByKeycode_volumeUp() {
        let result = SystemActionInfo.find(byOutput: "volu")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "volume-up")
    }

    func testFindByKeycode_volumeDown() {
        let result = SystemActionInfo.find(byOutput: "voldwn")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "volume-down")
    }

    func testFindByKeycode_brightnessUp() {
        let result = SystemActionInfo.find(byOutput: "brup")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "brightness-up")
    }

    func testFindByKeycode_brightnessDown() {
        let result = SystemActionInfo.find(byOutput: "brdown")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "brightness-down")
    }

    // MARK: - Lookup by Simulator Name

    func testFindBySimulatorName_mediaPlayPause() {
        let result = SystemActionInfo.find(byOutput: "MediaPlayPause")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "play-pause")
    }

    func testFindBySimulatorName_mediaNextSong() {
        let result = SystemActionInfo.find(byOutput: "MediaNextSong")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "next-track")
    }

    func testFindBySimulatorName_mediaPreviousSong() {
        let result = SystemActionInfo.find(byOutput: "MediaPreviousSong")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "prev-track")
    }

    func testFindBySimulatorName_volUp() {
        let result = SystemActionInfo.find(byOutput: "VolUp")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "volume-up")
    }

    func testFindBySimulatorName_volDown() {
        let result = SystemActionInfo.find(byOutput: "VolDown")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "volume-down")
    }

    func testFindBySimulatorName_brightnessUp() {
        let result = SystemActionInfo.find(byOutput: "BrightnessUp")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "brightness-up")
    }

    func testFindBySimulatorName_brightnessDown() {
        let result = SystemActionInfo.find(byOutput: "BrightnessDown")
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.id, "brightness-down")
    }

    // MARK: - Not Found

    func testFindByOutput_unknownReturnsNil() {
        let result = SystemActionInfo.find(byOutput: "nonexistent-action")
        XCTAssertNil(result)
    }

    func testFindByOutput_emptyStringReturnsNil() {
        let result = SystemActionInfo.find(byOutput: "")
        XCTAssertNil(result)
    }

    // MARK: - Kanata Output Generation

    func testKanataOutput_pushMsgAction() {
        let action = SystemActionInfo(id: "spotlight", name: "Spotlight", sfSymbol: "magnifyingglass")
        XCTAssertEqual(action.kanataOutput, "(push-msg \"system:spotlight\")")
    }

    func testKanataOutput_directKeycode() {
        let action = SystemActionInfo(
            id: "play-pause",
            name: "Play/Pause",
            sfSymbol: "playpause",
            output: .hidKeycode("pp", simulatorName: "MediaPlayPause")
        )
        XCTAssertEqual(action.kanataOutput, "pp")
    }

    func testKanataOutput_modifierCombo() {
        let action = SystemActionInfo(
            id: "cut",
            name: "Cut",
            sfSymbol: "scissors",
            output: .modifierCombo("C-x")
        )
        XCTAssertEqual(action.kanataOutput, "C-x")
    }

    // MARK: - Output Type Classification

    func testIsMediaKey_trueForHidKeycodeAction() {
        let mediaAction = SystemActionInfo.find(byOutput: "pp")
        XCTAssertTrue(mediaAction?.isMediaKey ?? false)
        XCTAssertFalse(mediaAction?.isSystemAction ?? true)
        XCTAssertFalse(mediaAction?.isEditingShortcut ?? true)
    }

    func testIsSystemAction_trueForPushMessageAction() {
        let systemAction = SystemActionInfo.find(byOutput: "spotlight")
        XCTAssertTrue(systemAction?.isSystemAction ?? false)
        XCTAssertFalse(systemAction?.isMediaKey ?? true)
        XCTAssertFalse(systemAction?.isEditingShortcut ?? true)
    }

    func testIsEditingShortcut_trueForModifierComboAction() {
        let editingAction = SystemActionInfo.find(byOutput: "cut")
        XCTAssertTrue(editingAction?.isEditingShortcut ?? false)
        XCTAssertFalse(editingAction?.isMediaKey ?? true)
        XCTAssertFalse(editingAction?.isSystemAction ?? true)
    }

    func testEditingShortcut_kanataKeycodeIsNil() {
        // Modifier combos must not leak into kanataKeycode — that field is
        // reserved for HID keycodes like "pp" or "mute".
        let cut = SystemActionInfo.find(byOutput: "cut")
        XCTAssertNil(cut?.kanataKeycode)
        XCTAssertNil(cut?.simulatorName)
    }

    func testFindByModifierCombo_cut() {
        let result = SystemActionInfo.find(byOutput: "M-x")
        XCTAssertEqual(result?.id, "cut")
    }

    func testFindByModifierCombo_redo() {
        let result = SystemActionInfo.find(byOutput: "M-S-z")
        XCTAssertEqual(result?.id, "redo")
    }

    /// macOS edits with Command. These once sent Control, which does nothing useful.
    func testEditingActionsAndPresetsSendCommand() {
        let expected = ["cut": "M-x", "copy": "M-c", "paste": "M-v", "undo": "M-z", "redo": "M-S-z",
                        "select-all": "M-a", "save": "M-s", "find": "M-f"]
        for (id, output) in expected {
            XCTAssertEqual(SystemActionInfo.allActions.first { $0.id == id }?.kanataOutput, output, id)
            if id != "find" {
                XCTAssertNotNil(KeyAction.rawKanata(output).commonDisplayInfo, id)
            }
        }
        XCTAssertNil(SystemActionInfo.find(byOutput: "C-c"), "Control-C is not Copy on a Mac")

        let undo = PackRegistry.chordGroups.bindings.first { $0.input == "e+r" }
        XCTAssertEqual(undo?.output, "M-z")
        let chords = ChordGroupsConfig.benVallackPreset.groups.flatMap(\.chords)
        XCTAssertEqual(chords.first { $0.keys == ["s", "d", "f"] }?.action, .rawKanata("M-x"))
        XCTAssertEqual(chords.first { $0.keys == ["e", "r"] }?.action, .rawKanata("M-z"))
    }

    func testSavedPresetChordsMoveToCommandAndOtherControlShortcutsStay() throws {
        var saved = ChordGroupsConfig.benVallackPreset
        let own = ChordDefinition(id: UUID(), keys: ["w", "e"], action: .rawKanata("C-x"))
        for group in saved.groups.indices {
            for chord in saved.groups[group].chords.indices {
                switch saved.groups[group].chords[chord].action {
                case .rawKanata("M-x"): saved.groups[group].chords[chord].action = .rawKanata("C-x")
                case .rawKanata("M-z"): saved.groups[group].chords[chord].action = .rawKanata("C-z")
                default: break
                }
            }
        }
        // Older versions also saved the preset as two groups, which the engine refuses.
        let editing = try ChordGroup(id: XCTUnwrap(UUID(uuidString: "BA000000-0000-0000-0000-000000000002")), name: "Editing", timeout: 400,
                                     chords: Array(saved.groups[0].chords[4...]) + [own])
        saved.groups[0].chords.removeSubrange(4...)
        saved.groups.append(editing)
        saved.activeGroupID = editing.id

        let loaded = try JSONDecoder().decode(ChordGroupsConfig.self, from: JSONEncoder().encode(saved))

        var expected = ChordGroupsConfig.benVallackPreset
        expected.groups[0].chords.append(own)
        XCTAssertEqual(loaded, expected)
    }

    func testSavedPickedEditActionsMoveToCommandAndRecordedControlShortcutsStay() throws {
        func reload(_ output: String, notes: String?, device: Bool = false) throws -> CustomRule {
            // On one device only, the rule's own action is its input: other keyboards are unchanged.
            var rule = CustomRule(input: device ? output : "f1", action: .keystroke(key: output))
            rule.notes = notes
            if device {
                rule.deviceOverrides = [DeviceKeyOverride(deviceHash: "test", output: .keystroke(key: output), behavior: nil)]
            }
            return try JSONDecoder().decode(CustomRule.self, from: JSONEncoder().encode(rule))
        }

        XCTAssertEqual(try reload("C-c", notes: "Copy [base layer]").action, .keystroke(key: "M-c"))
        XCTAssertEqual(try reload("C-S-z", notes: "Redo [nav layer]").action, .keystroke(key: "M-S-z"))
        XCTAssertEqual(try reload("C-a", notes: "Select All [base layer]").action, .keystroke(key: "M-a"))
        let oneKeyboard = try reload("C-c", notes: "Copy [base layer]", device: true)
        XCTAssertEqual(oneKeyboard.deviceOverrides?.first?.output, .keystroke(key: "M-c"))
        XCTAssertEqual(oneKeyboard.action, .keystroke(key: "C-c"))
        XCTAssertEqual(try reload("C-c", notes: "Created via Mapper [base layer]").action, .keystroke(key: "C-c"))
        XCTAssertEqual(try reload("C-c", notes: nil).action, .keystroke(key: "C-c"))
        XCTAssertEqual(try reload("C-k", notes: "Kill Line [base layer]").action, .keystroke(key: "C-k"))
    }

    // MARK: - All Actions Coverage

    func testAllActions_containsExpectedCount() {
        // 7 push-msg + 11 media/HID keys + 22 editing shortcuts = 40 total
        XCTAssertEqual(SystemActionInfo.allActions.count, 40)
    }

    func testAllActions_pushMsgActions() {
        let pushMsgActions = SystemActionInfo.allActions.filter(\.isSystemAction)
        XCTAssertEqual(pushMsgActions.count, 7)

        let ids = Set(pushMsgActions.map(\.id))
        XCTAssertTrue(ids.contains("spotlight"))
        XCTAssertTrue(ids.contains("mission-control"))
        XCTAssertTrue(ids.contains("launchpad"))
        XCTAssertTrue(ids.contains("dnd"))
        XCTAssertTrue(ids.contains("notification-center"))
        XCTAssertTrue(ids.contains("dictation"))
        XCTAssertTrue(ids.contains("siri"))
    }

    func testAllActions_mediaKeys() {
        let mediaKeys = SystemActionInfo.allActions.filter(\.isMediaKey)
        XCTAssertEqual(mediaKeys.count, 11)

        let ids = Set(mediaKeys.map(\.id))
        XCTAssertTrue(ids.contains("play-pause"))
        XCTAssertTrue(ids.contains("next-track"))
        XCTAssertTrue(ids.contains("prev-track"))
        XCTAssertTrue(ids.contains("mute"))
        XCTAssertTrue(ids.contains("volume-up"))
        XCTAssertTrue(ids.contains("volume-down"))
        XCTAssertTrue(ids.contains("brightness-up"))
        XCTAssertTrue(ids.contains("brightness-down"))
    }

    func testAllActions_editingShortcuts() {
        let editing = SystemActionInfo.allActions.filter(\.isEditingShortcut)
        XCTAssertEqual(editing.count, 22)

        let ids = Set(editing.map(\.id))
        XCTAssertTrue(ids.contains("cut"))
        XCTAssertTrue(ids.contains("copy"))
        XCTAssertTrue(ids.contains("paste"))
        XCTAssertTrue(ids.contains("undo"))
        XCTAssertTrue(ids.contains("redo"))
        XCTAssertTrue(ids.contains("select-all"))
        XCTAssertTrue(ids.contains("save"))
        XCTAssertTrue(ids.contains("find"))
    }

    func testAllActions_categoriesArePartition() {
        // Every action belongs to exactly one category.
        for action in SystemActionInfo.allActions {
            let flags = [action.isSystemAction, action.isMediaKey, action.isEditingShortcut]
            XCTAssertEqual(flags.filter { $0 }.count, 1, "Action \(action.id) must be in exactly one category")
        }
    }
}
