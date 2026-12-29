import AppKit
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// Cancelling, removing and undoing a behavior in the Mapper: cancelling writes
/// nothing, removing changes one action, and undo brings the whole rule back.
@MainActor
final class MapperBehaviorEditingTests: KeyPathTestCase {
    private final class StubCapture: KeyboardCapture {
        var deliver: ((KeySequence) -> Void)?
        override func startSequenceCapture(mode _: CaptureMode, callback: @escaping (KeySequence) -> Void) {
            deliver = callback
        }

        override func stopCapture() {}
    }

    private var directory: URL!
    private var coordinator: RuntimeCoordinator!
    private var service: ConfigurationService!
    private var reloadSucceeds = true

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("behavior-editing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        service = ConfigurationService.sessionTestService(configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules)
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
        manager.ruleCollections = []
        manager.customRules = []
        try await service.saveRuleState(ruleCollections: [], customRules: [], collectionStore: collections, customStore: rules)
        coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        manager.onRulesChanged = { [weak self] in
            let applied = self?.reloadSucceeds ?? false
            return ReloadResult(success: applied, response: nil, errorMessage: applied ? nil : "injected", disposition: applied ? .applied : .rejected)
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        coordinator = nil
        service = nil
        directory = nil
        try await super.tearDown()
    }

    private var rules: [CustomRule] {
        coordinator.ruleCollectionsManager.customRules
    }

    private func persistFixture() async throws {
        let store = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        try await store.saveRules(rules)
    }

    private var config: String {
        (try? String(contentsOfFile: service.configurationPath, encoding: .utf8)) ?? ""
    }

    func testPickedScriptWaitsUntilScriptsAreAllowed() throws {
        let suite = "mapper-scripts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let security = ScriptSecurityService(defaults: defaults, approvals: InMemoryScriptApprovalStore())
        let script = MapperViewModel.PickedScript(path: "~/bin/deploy.sh", name: "deploy")
        let vm = MapperViewModel()

        XCTAssertTrue(vm.holdUntilScriptsAllowed(script, security: security))
        XCTAssertEqual(vm.scriptAwaitingPermission, script)

        vm.scriptAwaitingPermission = nil
        security.isScriptExecutionEnabled = true
        XCTAssertFalse(vm.holdUntilScriptsAllowed(script, security: security))
        XCTAssertNil(vm.scriptAwaitingPermission)
    }

    private func mapper(output: String = "esc") -> MapperViewModel {
        let vm = MapperViewModel()
        vm.kanataManager = coordinator
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: output)
        return vm
    }

    private func withBridge(_ body: () async throws -> Void) async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            try await body()
        }
    }

    // MARK: - Remove and undo

    func testRemovingHoldSavesTheTapAloneAndUndoRestoresBoth() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let original = try XCTUnwrap(rules.first)
            var undo: RuleCollectionsManager.RemapUndo?
            vm.onRemapApplied = { _, _, applied in undo = applied }

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertEqual(rules.map(\.id), [original.id])
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertNil(rules.first?.behavior)
            XCTAssertEqual(vm.holdAction, "")
            XCTAssertFalse(config.contains("esc lctl"))

            let undone = try await coordinator.ruleCollectionsManager.undoRemap(XCTUnwrap(undo))
            XCTAssertTrue(undone)
            XCTAssertEqual(rules.first?.behavior, original.behavior)
            XCTAssertTrue(config.contains("esc lctl"))
            vm.reloadStoredBehavior(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, "lctl")
        }
    }

    func testRemovingHoldFromAPlainKeyLeavesNoRule() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.count, 1)

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertTrue(rules.isEmpty)
        }
    }

    func testDoubleTapIsKeptWhileTripleTapIsSet() async throws {
        try await withBridge {
            let vm = mapper()
            vm.doubleTapAction = "tab"
            vm.tapDanceSteps = [(label: "Triple Tap", action: "ret", isRecording: false)]
            await vm.save(kanataManager: coordinator)
            let before = config

            let refused = await vm.removeBehavior(.multiTap(2), kanataManager: coordinator)

            XCTAssertFalse(refused)
            XCTAssertEqual(vm.statusMessage, MapperViewModel.laterTapRefusal)
            XCTAssertEqual(vm.doubleTapAction, "tab")
            XCTAssertEqual(config, before)

            let removed = await vm.removeBehavior(.multiTap(3), kanataManager: coordinator)
            XCTAssertTrue(removed, vm.statusMessage ?? "")
            XCTAssertTrue(config.contains("(esc tab))"))
        }
    }

    func testARejectedRemovalKeepsTheRuleAndTheEditor() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let savedRules = directory.appendingPathComponent("CustomRules.json")
            let before = try (Data(contentsOf: savedRules), config)
            reloadSucceeds = false

            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

            XCTAssertFalse(removed)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.holdAction, "lctl")
            XCTAssertEqual(try Data(contentsOf: savedRules), before.0)
            XCTAssertEqual(config, before.1)
            XCTAssertNotNil(rules.first?.behavior)
            XCTAssertFalse(vm.isSaving)
        }
    }

    func testRemovingAnActionThatNeverSavedOnlyClearsTheEditor() async {
        let vm = mapper()
        vm.holdAction = "lctl"
        let before = config

        let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)

        XCTAssertTrue(removed)
        XCTAssertEqual(vm.holdAction, "")
        XCTAssertEqual(config, before)
    }

    // MARK: - Cancel

    private func tab(_ capture: StubCapture) async {
        capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
        await Task.yield()
    }

    func testCancellingADoubleTapCaptureRestoresTheOldActionAndCommitsNothing() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.doubleTapAction = "ret"
        vm.toggleDoubleTapRecording()
        vm.multiTapUpdateHandler?("tab")
        XCTAssertEqual(vm.doubleTapAction, "tab")

        vm.stopAllRecording()

        XCTAssertEqual(vm.doubleTapAction, "ret")
        XCTAssertFalse(vm.isRecordingDoubleTap)
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)

        // A key already on its way arrives after the cancel.
        await tab(capture)
        XCTAssertEqual(vm.doubleTapAction, "ret")
        XCTAssertNil(vm.multiTapPendingSequence)
    }

    func testFinishedCapturesCommitOnceIncludingTripleTap() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        let sequence = KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .single)
        for (commits, count) in [2, 3].enumerated() {
            vm.toggleMultiTapRecording(for: count)
            vm.multiTapPendingSequence = sequence
            vm.finalizeMultiTapSequence()
            XCTAssertEqual(vm.multiTapAction(for: count), "tab")
            XCTAssertEqual(vm.committedBehaviorCaptures, commits + 1)
        }
    }

    func testAHoldCaptureEndsWhenAnotherKeyIsSelected() {
        let vm = mapper()
        vm.startHoldCapture()
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")

        XCTAssertFalse(vm.isRecordingHold)
        XCTAssertNil(vm.simpleKeyCaptureMonitor)
        vm.completeHoldCapture("lctl")
        XCTAssertEqual(vm.holdAction, "")
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)
    }

    func testRefreshingTheSameKeyKeepsACaptureInProgress() {
        let vm = mapper()
        vm.startHoldCapture()
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "esc")
        XCTAssertTrue(vm.isRecordingHold)

        vm.completeHoldCapture("lctl")
        XCTAssertEqual(vm.holdAction, "lctl")
        XCTAssertEqual(vm.committedBehaviorCaptures, 1)
    }

    func testTripleTapDoesNotFollowToTheNextKey() {
        let vm = mapper()
        vm.doubleTapAction = "tab"
        vm.tapDanceSteps = [(label: "Triple Tap", action: "ret", isRecording: false)]
        vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")
        XCTAssertTrue(vm.tapDanceSteps.isEmpty)
        XCTAssertNil(vm.multiTapAction(for: 2))
    }

    func testReselectingSameKeyDiscardsUnfinishedCapture() async throws {
        try await withBridge {
            let vm = mapper()
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
            vm.stopRecording()
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "b")
            await vm.pendingCaptureSave?.value
            XCTAssertFalse(vm.isSaving)
            XCTAssertTrue(rules.isEmpty)
            XCTAssertNil(vm.statusMessage)
        }
    }

    func testSwitchingKeysDiscardsUnfinishedCapture() async throws {
        try await withBridge {
            let vm = mapper()
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
            vm.setInputFromKeyClick(keyCode: 0, inputLabel: "a", outputLabel: "b")
            await vm.pendingCaptureSave?.value
            XCTAssertFalse(vm.isSaving)
            XCTAssertTrue(rules.isEmpty)
            XCTAssertNil(vm.statusMessage)
        }
    }

    func testShortcutReplacesURLOnlyWhenCaptured() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        vm.selectedURL = "https://example.com"
        vm.startOutputRecording()
        vm.stopRecording()
        XCTAssertEqual(vm.selectedURL, "https://example.com")
        vm.startOutputRecording()
        vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
        XCTAssertNil(vm.selectedURL)
        XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "tab")
        vm.kanataManager = nil
        vm.stopRecording()
    }

    func testScopedEditsCannotRevertOrReplaceGlobalRule() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let original = try XCTUnwrap(rules.first)
            vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.editor", displayName: "Editor", icon: NSImage())
            vm.revertToKeystroke()
            XCTAssertFalse(vm.canClearGlobalMapping)
            XCTAssertTrue(vm.statusIsError)
            vm.selectedURL = "https://example.com"
            await vm.saveURLMapping(kanataManager: coordinator)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(rules.first?.action, original.action)
            XCTAssertEqual(rules.count, 1)
        }
    }

    func testSequenceDropsInferredAppScope() {
        let vm = mapper()
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.first"
        vm.keyboardCapture = StubCapture()
        vm.startInputRecording()
        let f = KeyPress(baseKey: "f", modifiers: [], keyCode: 3)
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [f], captureMode: .sequence)
        vm.updateRecordedOutput(3, mapping: ("base", info))
        XCTAssertEqual(vm.selectedAppCondition?.bundleIdentifier, "test.first")
        vm.inputSequence = KeySequence(keys: [f, KeyPress(baseKey: "g", modifiers: [], keyCode: 5)], captureMode: .sequence)
        vm.updateRecordedOutput(3, mapping: ("base", info))
        vm.stopRecording()
        XCTAssertNil(vm.selectedAppCondition)
        XCTAssertNotEqual(vm.outputSequence?.keys.first?.baseKey, "b")
    }

    func testEditingEnabledRuleByIDPreservesItsBehaviors() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            var saved = try XCTUnwrap(rules.first)
            saved.isEnabled = true
            saved.shiftedOutput = "tab"
            coordinator.ruleCollectionsManager.customRules = [saved]
            try await persistFixture()

            let editor = mapper()
            editor.presetRuleID = saved.id
            editor.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(editor.holdAction, "lctl")
            XCTAssertTrue(editor.hasShiftedOutputConfigured)
            editor.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await editor.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.id, saved.id)
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "b"))
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            XCTAssertEqual(rules.first?.isEnabled, true)
        }
    }

    func testEditingDisabledRuleByIDPreservesItsBehaviors() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            var saved = try XCTUnwrap(rules.first)
            saved.isEnabled = false
            saved.shiftedOutput = "tab"
            coordinator.ruleCollectionsManager.customRules = [saved]
            try await persistFixture()

            let editor = mapper()
            editor.presetRuleID = saved.id
            editor.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(editor.holdAction, "lctl")
            XCTAssertTrue(editor.hasShiftedOutputConfigured)
            editor.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await editor.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.id, saved.id)
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "b"))
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            XCTAssertEqual(rules.first?.isEnabled, false)
        }
    }

    func testClearNonDefaultKeyAfterEditorResets() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.input, "f")
            let removal = try XCTUnwrap(vm.clear())
            let removed = await removal.value
            XCTAssertTrue(removed)
            XCTAssertTrue(rules.isEmpty)
        }
    }

    func testReassignAfterResetTargetsReplacement() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            _ = try XCTUnwrap(rules.first)
            coordinator.ruleCollectionsManager.customRules[0].isEnabled = false
            try await persistFixture()
            let id = try XCTUnwrap(rules.first?.id)
            vm.presetRuleID = id
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            await vm.resetSelectedRule(id, manager: coordinator)
            XCTAssertTrue(rules.isEmpty)
            XCTAssertNil(vm.presetRuleID)
            XCTAssertNil(vm.lastSavedRuleID)
            XCTAssertEqual(vm.holdAction, "")
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "f")
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            XCTAssertNotEqual(try XCTUnwrap(rules.first?.id), id)
            XCTAssertTrue(vm.canClearGlobalMapping)
        }
    }

    func testAppAssignmentDoesNotRestoreDisabledShift() async throws {
        try await withBridge {
            let vm = mapper()
            coordinator.ruleCollectionsManager.customRules = [
                CustomRule(input: "f", action: .keystroke(key: "b"), shiftedOutput: "tab", isEnabled: false)
            ]
            let app = AppLaunchInfo(name: "Calendar", bundleIdentifier: "com.apple.iCal", icon: NSImage())
            var saved = coordinator.makeCustomRule(input: "f", output: app.kanataOutput, layer: .base)
            vm.keepAddedBehavior(in: &saved, kanataManager: coordinator)
            XCTAssertTrue(saved.isEnabled)
            XCTAssertNil(saved.shiftedOutput)
            vm.selectedApp = app
            await vm.saveAppLaunchMapping(kanataManager: coordinator)
            let persisted = try XCTUnwrap(rules.first, vm.statusMessage ?? "")
            XCTAssertTrue(persisted.isEnabled)
            XCTAssertNil(persisted.shiftedOutput)
        }
    }

    func testCancellingPickedKeystrokeKeepsSavedRemap() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let saved = try XCTUnwrap(rules.first)
            vm.keyboardCapture = StubCapture()
            vm.startPickedKeystroke()
            XCTAssertTrue(vm.isRecordingOutput)
            vm.stopRecording()
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
            XCTAssertEqual(vm.lastSavedRuleID, saved.id)
            XCTAssertFalse(vm.isSaving)
        }
    }

    func testTurningOffAnOpenPresetLeavesItsEffectiveKey() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let saved = try XCTUnwrap(rules.first)
            vm.presetRuleID = saved.id
            vm.finishedTurningOff(saved.id, manager: coordinator)
            XCTAssertEqual(vm.presetRuleID, saved.id)
            XCTAssertTrue(vm.statusIsError)
            coordinator.ruleCollectionsManager.customRules[0].isEnabled = false
            try await persistFixture()
            vm.finishedTurningOff(saved.id, manager: coordinator)
            XCTAssertNil(vm.presetRuleID)
            XCTAssertEqual(vm.holdAction, "")
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "f")
        }
    }

    func testEnabledPresetAcceptsUndoRefresh() {
        let vm = mapper()
        var saved = CustomRule(input: "f", action: .keystroke(key: "b"))
        vm.presetRuleID = saved.id
        XCTAssertFalse(vm.keepsPresetDuringRefresh(saved))
        XCTAssertTrue(vm.keepsPresetDuringRefresh(saved, overrideBundleID: "test.editor"))
        saved.isEnabled = false
        XCTAssertTrue(vm.keepsPresetDuringRefresh(saved))
    }

    func testRejectedResetKeepsSavedActionAndHold() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let original = try XCTUnwrap(rules.first)
            reloadSucceeds = false
            let reset = try XCTUnwrap(vm.revertToKeystroke())
            let removed = await reset.value
            XCTAssertFalse(removed)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
            XCTAssertEqual(vm.holdAction, "lctl")
            XCTAssertEqual(rules.first?.id, original.id)
        }
    }

    func testShortcutReplacesExistingMacro() async throws {
        try await withBridge {
            let vm = mapper()
            vm.macroBehavior = MacroBehavior(text: "hello", source: .text)
            await vm.save(kanataManager: coordinator)
            XCTAssertNotNil(rules.first?.behavior)
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.action, .keystroke(key: "b"))
            XCTAssertNil(rules.first?.behavior)
        }
    }

    func testCancellingInputReturnsToPreviousKeyAndRule() {
        let vm = mapper()
        let rule = CustomRule(input: "f", action: .keystroke(key: "esc"))
        coordinator.ruleCollectionsManager.customRules = [rule, CustomRule(input: "a", action: .keystroke(key: "b"))]
        vm.presetRuleID = rule.id
        vm.keyboardCapture = StubCapture()
        vm.startInputRecording()
        vm.stopRecording()
        XCTAssertEqual(vm.inputKeyCode, 3)
        XCTAssertEqual(vm.inputSequence?.keys.first?.baseKey, "f")
        XCTAssertEqual(vm.presetRuleID, rule.id)
        XCTAssertEqual(vm.storedRule(kanataManager: coordinator)?.id, rule.id)
    }

    func testSequenceDoesNotOwnFirstKeysRule() throws {
        let vm = mapper()
        let plain = CustomRule(input: "f", action: .keystroke(key: "esc"))
        coordinator.ruleCollectionsManager.customRules = [plain]
        vm.inputSequence = KeySequence(keys: [
            KeyPress(baseKey: "f", modifiers: [], keyCode: 3),
            KeyPress(baseKey: "g", modifiers: [], keyCode: 5)
        ], captureMode: .sequence)
        XCTAssertNil(vm.storedRule(kanataManager: coordinator))
        XCTAssertNil(vm.layerAssignmentInput)
        XCTAssertFalse(vm.canInheritPhysicalHold)
        let sequence = CustomRule(input: "f g", action: .keystroke(key: "b"))
        coordinator.ruleCollectionsManager.customRules = [plain, sequence]
        XCTAssertEqual(vm.storedRule(kanataManager: coordinator)?.id, sequence.id)
        let preset = try XCTUnwrap(MapperDrawerSelectionRequest.preset(sequence))
        XCTAssertEqual(preset["inputKey"] as? String, "f g")
        XCTAssertNotNil(MapperDrawerSelectionRequest.appPreset(input: "rctl a", output: "b", bundleID: "test.editor", name: "Editor"))
    }

    func testAddingHoldCannotRemoveSavedShift() async throws {
        try await withBridge {
            let vm = mapper()
            vm.applyShiftedOutputPreset("tab")
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            XCTAssertNil(rules.first?.behavior)
            XCTAssertTrue(vm.statusIsError)
        }
    }

    func testLayerRefreshWaitsForCompleteInput() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        vm.startInputRecording()
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .sequence)
        XCTAssertFalse(vm.acceptsLayerRefresh)
        vm.stopRecording()
        XCTAssertTrue(vm.acceptsLayerRefresh)
    }

    func testRecordingOutputBeforeInputTimerKeepsHold() async throws {
        try await withBridge {
            let original = mapper()
            original.holdAction = "lctl"
            await original.save(kanataManager: coordinator)
            let vm = mapper()
            vm.keyboardCapture = StubCapture()
            vm.startInputRecording()
            vm.inputKeyCode = 3
            vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
            vm.toggleOutputRecording()
            XCTAssertEqual(vm.holdAction, "lctl")
            vm.stopRecording()
        }
    }

    func testRecordingAnAppOverrideSelectsItsScope() {
        let vm = mapper()
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.editor"
        info.overrideAppName = "Editor"
        vm.applyRecordedAppScope(info)
        XCTAssertEqual(vm.selectedAppCondition?.bundleIdentifier, "test.editor")
        XCTAssertFalse(vm.canClearGlobalMapping)
    }

    func testExplicitAppWinsOverEffectiveOverride() {
        let vm = mapper()
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.second", displayName: "Second", icon: NSImage())
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.first"
        vm.applyRecordedAppScope(info)
        XCTAssertEqual(vm.selectedAppCondition?.bundleIdentifier, "test.second")
    }

    func testEditingAppPunctuationPreservesCapturedSpelling() {
        var map = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [])
        MapperViewModel.setOverride(",", action: .keystroke(key: "b"), in: &map)
        MapperViewModel.setOverride("comma", action: .keystroke(key: "c"), in: &map)
        XCTAssertEqual(map.overrides.map(\.inputKey), [","])
        XCTAssertEqual(map.overrides.first?.action, .keystroke(key: "c"))
    }

    func testModifiedPresetDoesNotRefreshFromPlainKey() {
        let vm = mapper()
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "C-f", outputLabel: "b")
        XCTAssertFalse(vm.acceptsLayerRefresh)
        XCTAssertEqual(vm.currentInputKanataString(), "C-f")
        XCTAssertNil(vm.layerAssignmentInput)
    }

    func testAppOverrideRecognizesCapturedPhysicalAliases() {
        for (key, name) in [("-", "minus"), ("=", "equal"), ("kpenter", "kprt"), ("clear", "nlck")] {
            var map = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [])
            MapperViewModel.setOverride(key, action: .keystroke(key: "b"), in: &map)
            MapperViewModel.setOverride(name, action: .keystroke(key: "c"), in: &map)
            XCTAssertEqual(map.overrides.map(\.inputKey), [key])
            XCTAssertEqual(map.overrides.first?.action, .keystroke(key: "c"))
        }
    }

    func testDelayedBehaviorCaptureDoesNotBelongToNextInput() {
        let vm = mapper()
        vm.setAddedAction("lctl", for: .hold)
        XCTAssertTrue(vm.behaviorCaptureIsCurrent)
        vm.setInputFromKeyClick(keyCode: 0, inputLabel: "a", outputLabel: "a")
        XCTAssertFalse(vm.behaviorCaptureIsCurrent)
    }

    func testEverywhereRestoresGlobalHoldAfterAppOverride() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.editor", displayName: "Editor", icon: NSImage())
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, "")
            vm.selectEverywhere()
            XCTAssertEqual(vm.holdAction, "lctl")
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .single))
            await vm.save(kanataManager: coordinator)
            XCTAssertNotNil(rules.first?.behavior)
        }
    }

    func testMultipleModifiersRetainTheirOriginalSpelling() {
        let vm = mapper()
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "C-S-f", outputLabel: "b")
        XCTAssertEqual(vm.currentInputKanataString(), "C-S-f")
        for name in ["lcmd", "spacebar"] {
            XCTAssertNotNil(MapperDrawerSelectionRequest.preset(CustomRule(input: name, action: .keystroke(key: "b"))))
        }
    }

    func testEditingSecondRulePreservesFirstAndRejectsStalePreset() async throws {
        try await withBridge {
            let vm = mapper()
            let first = CustomRule(input: "f", action: .keystroke(key: "b"))
            let second = CustomRule(input: "f", action: .keystroke(key: "c"), isEnabled: false)
            let savedFirst = await coordinator.saveCustomRule(first, skipReload: false)
            let savedSecond = await coordinator.saveCustomRule(second, skipReload: false)
            XCTAssertTrue(savedFirst && savedSecond)
            XCTAssertEqual(Set(rules.map(\.id)), Set([first.id, second.id]))
            vm.presetRuleID = second.id
            XCTAssertEqual(vm.storedRule(kanataManager: coordinator)?.id, second.id)
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first(where: { $0.id == first.id })?.action, first.action)
            XCTAssertEqual(rules.first(where: { $0.id == second.id })?.action, .keystroke(key: "esc"))
            let held = coordinator.rulesManager.prepareHoldLayerRemap(input: "f", source: .base, target: .navigation, fallbackTap: .keystroke(key: "f"), ruleID: second.id)
            XCTAssertNil(held, "An off preset cannot change an active rule's Hold")
            await vm.resetSelectedRule(second.id, manager: coordinator)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "b")
            XCTAssertEqual(vm.presetRuleID, first.id)
            let beforeStaleEdit = rules
            XCTAssertEqual(beforeStaleEdit.map(\.id), [first.id])
            vm.presetRuleID = second.id
            await vm.save(kanataManager: coordinator)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(rules, beforeStaleEdit)
        }
    }

    func testShiftStillShowsExistingHold() {
        let model = MapperBehaviorRows(tap: "A", hold: "Control", doubleTap: "", tripleTap: "", selected: .tap, hasCustomShift: true)
        XCTAssertTrue(model.rows.contains { $0.kind == .hold })
        XCTAssertTrue(model.additions.allSatisfy { $0.unavailableReason != nil })
    }

    func testSpacedAliasIsOneKey() throws {
        let rule = CustomRule(input: "left shift", action: .keystroke(key: "b"))
        let preset = try XCTUnwrap(MapperDrawerSelectionRequest.preset(rule))
        XCTAssertEqual(preset["keyCode"] as? UInt16, 56)
        let vm = mapper()
        vm.setInputFromKeyClick(keyCode: 56, inputLabel: rule.input, outputLabel: "b")
        XCTAssertFalse(vm.hasSequenceInput)
        XCTAssertEqual(vm.currentInputKanataString(), rule.input)
    }

    func testKeyboardSelectionPrefersEnabledRuleAndAcceptsLayerAliases() {
        let vm = mapper()
        let off = CustomRule(input: "spc", action: .keystroke(key: "a"), isEnabled: false)
        let active = CustomRule(input: "spc", action: .keystroke(key: "b"))
        coordinator.ruleCollectionsManager.customRules = [off, active]
        vm.setInputFromKeyClick(keyCode: 49, inputLabel: "space", outputLabel: "b")
        XCTAssertTrue(vm.matchesLayerInput(active.input))
        XCTAssertEqual(vm.storedRule(kanataManager: coordinator)?.id, active.id)
        XCTAssertEqual(LiveKeyboardOverlayController.resettableRule(input: "space", layer: "base", in: rules)?.id, active.id)
        XCTAssertEqual(LiveKeyboardOverlayController.resettableRule(input: "space", layer: "base", in: rules, matching: off.id)?.id, off.id)
        XCTAssertEqual(coordinator.makeCustomRule(input: "space", output: "c", layer: .base).id, active.id)
    }

    func testAdvancedResetRespectsDisabledRulesAndReloadsSurvivors() async throws {
        try await withBridge {
            let vm = mapper()
            let off = CustomRule(input: "f", action: .keystroke(key: "c"), isEnabled: false)
            let active = CustomRule(input: "f", action: .keystroke(key: "b"))
            _ = await coordinator.saveCustomRule(off, skipReload: false)
            vm.finishedTurningOff(off.id, manager: coordinator)
            XCTAssertFalse(vm.canClearGlobalMapping)
            _ = await coordinator.saveCustomRule(active, skipReload: false)
            vm.presetRuleID = off.id
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            let reset = try XCTUnwrap(vm.revertToKeystroke())
            let removed = await reset.value
            XCTAssertTrue(removed)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "b")
            XCTAssertEqual(vm.presetRuleID, active.id)
            XCTAssertEqual(rules.map(\.id), [active.id])
        }
    }

    func testResetMenuRecognizesAlias() {
        let rule = CustomRule(input: "spc", action: .keystroke(key: "b"))
        XCTAssertTrue(LiveKeyboardOverlayController.resettableInputs(in: [rule], layer: "base").contains("space"))
    }

    func testEverywhereLayerTapExcludesAppOutput() {
        let vm = mapper(output: "f")
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        XCTAssertEqual(vm.layerFallbackTap(info, input: "f"), .keystroke(key: "b"))
        info.overrideBundleID = "test.editor"
        XCTAssertEqual(vm.layerFallbackTap(info, input: "f"), .keystroke(key: "f"))
    }

    func testLayerRefreshCannotInterruptAdvancedCaptureOrSave() {
        let vm = mapper()
        vm.isRecordingHold = true
        XCTAssertFalse(vm.acceptsLayerRefresh)
        vm.isRecordingHold = false
        vm.isRecordingDoubleTap = true
        XCTAssertFalse(vm.acceptsLayerRefresh)
        vm.isRecordingDoubleTap = false
        vm.isSaving = true
        XCTAssertFalse(vm.acceptsLayerRefresh)
    }

    func testShiftedPickerKeepsPlainTap() async throws {
        try await withBridge {
            let vm = mapper()
            vm.applyShiftedOutputPreset("tab")
            vm.selectOutputKeystroke("b", shifted: true)
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertEqual(rules.first?.shiftedOutput, "b", vm.statusMessage ?? "no status")
        }
    }

    func testResetUnavailableDuringInputCapture() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        var rule = CustomRule(input: "f", action: .keystroke(key: "esc"))
        rule.deviceOverrides = [DeviceKeyOverride(deviceHash: "test", output: .keystroke(key: "a"), behavior: nil)]
        coordinator.ruleCollectionsManager.customRules = [rule]
        vm.presetRuleID = rule.id
        vm.startInputRecording()
        XCTAssertFalse(vm.canClearGlobalMapping)
        vm.stopRecording()
        XCTAssertFalse(vm.canClearGlobalMapping)
    }

    func testRejectedRemovalCannotRestoreIntoAnotherPreset() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let other = UUID()
            coordinator.ruleCollectionsManager.onRulesChanged = {
                vm.presetRuleID = other
                vm.holdAction = "lalt"
                return ReloadResult(success: false, response: nil, errorMessage: "injected", disposition: .rejected)
            }
            let removed = await vm.removeBehavior(.hold, kanataManager: coordinator)
            XCTAssertFalse(removed)
            XCTAssertEqual(vm.holdAction, "lalt")
            coordinator.ruleCollectionsManager.onRulesChanged = nil
        }
    }

    func testReassignAfterTurningOffKeepsOriginal() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let id = try XCTUnwrap(rules.first?.id)
            let manager = coordinator.ruleCollectionsManager
            _ = await manager.toggleCustomRule(id: id, isEnabled: false)
            vm.finishedTurningOff(id, manager: coordinator)
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            let replacement = try XCTUnwrap(rules.first(where: { $0.isEnabled }))
            XCTAssertNotEqual(id, replacement.id)
            XCTAssertEqual(replacement.action, .keystroke(key: "b"))
            _ = await manager.toggleCustomRule(id: replacement.id, isEnabled: false)
            vm.finishedTurningOff(replacement.id, manager: coordinator)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "f")
            _ = await manager.toggleCustomRule(id: id, isEnabled: true)
            XCTAssertEqual(rules.first(where: { $0.isEnabled })?.action, .keystroke(key: "esc"))
        }
    }

    func testJapaneseInputPresetsHaveHighlights() {
        for input in ["eisu", "kana"] {
            let rule = CustomRule(input: input, action: .keystroke(key: "esc"))
            XCTAssertNotNil(MapperDrawerSelectionRequest.preset(rule))
        }
    }

    func testEarlyStopCommitsCapturedMute() async throws {
        try await withBridge {
            let vm = mapper()
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "mute", modifiers: [], keyCode: 1007)], captureMode: .single))
            XCTAssertNil(vm.pendingCaptureSave)
            vm.stopRecording()
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(vm.selectedSystemAction?.id, "mute")
            XCTAssertEqual(rules.first?.action.kanataOutput, "mute")
        }
    }

    func testReopenMediaInputs() throws {
        for input in ["mute", "volu", "vold", "pp"] {
            let vm = mapper()
            let rule = CustomRule(input: input, action: .keystroke(key: "esc"))
            let info = try XCTUnwrap(MapperDrawerSelectionRequest.preset(rule))
            let code = try XCTUnwrap(info["keyCode"] as? UInt16)
            XCTAssertGreaterThanOrEqual(code, 1000)
            vm.setInputFromKeyClick(keyCode: code, inputLabel: input, outputLabel: "esc")
            XCTAssertEqual(vm.currentInputKanataString(), input)
        }
    }

    func testRemovingRejectedHoldKeepsDisabledHold() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let saved = try XCTUnwrap(rules.first)
            _ = await coordinator.ruleCollectionsManager.toggleCustomRule(id: saved.id, isEnabled: false)
            vm.finishedTurningOff(saved.id, manager: coordinator)
            let before = rules
            vm.holdAction = "lalt"
            reloadSucceeds = false
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)
            XCTAssertTrue(vm.statusIsError)
            reloadSucceeds = true
            _ = await vm.removeBehavior(.hold, kanataManager: coordinator)
            XCTAssertEqual(rules, before)
            XCTAssertEqual(vm.holdAction, "")
        }
    }

    func testInactiveShiftClickDoesNotPersist() async throws {
        try await withBridge {
            let vm = mapper()
            let off = CustomRule(input: "f", action: .keystroke(key: "f"), shiftedOutput: "tab", isEnabled: false)
            coordinator.ruleCollectionsManager.customRules = [off]
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f", shiftedOutputKey: "tab")
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertNil(vm.currentShiftedOutputKanataString())
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertNil(rules.first(where: { $0.isEnabled })?.shiftedOutput)
        }
    }

    func testPackOnlyHasNoGlobalReset() {
        let vm = mapper()
        var pack = RuleCollection(name: "Test", summary: "Test", category: .productivity,
                                  mappings: [KeyMapping(input: "f", action: .keystroke(key: "esc"))])
        pack.isEnabled = true
        coordinator.ruleCollectionsManager.ruleCollections = [pack]
        XCTAssertFalse(vm.canClearGlobalMapping)
        XCTAssertNil(vm.revertToKeystroke())
    }

    func testResetAllAndReassignA() async throws {
        try await withBridge {
            let vm = mapper()
            vm.setInputFromKeyClick(keyCode: 0, inputLabel: "a", outputLabel: "esc")
            await vm.save(kanataManager: coordinator)
            vm.presetRuleID = try XCTUnwrap(rules.first?.id)
            await vm.resetAllToDefaults(kanataManager: coordinator)
            XCTAssertNil(vm.presetRuleID)
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules.first?.action, .keystroke(key: "b"))
        }
    }

    func testPresetsWithoutPhysicalKeys() throws {
        for input in ["f21", "ins", "pause", "mute"] {
            let vm = mapper()
            let rule = CustomRule(input: input, action: .keystroke(key: "esc"))
            let info = try XCTUnwrap(MapperDrawerSelectionRequest.preset(rule))
            XCTAssertNotNil(MapperDrawerSelectionRequest.appPreset(input: input, output: "esc", bundleID: "test.editor", name: "Editor"))
            vm.setInputFromKeyClick(keyCode: info["keyCode"] as? UInt16, inputLabel: input, outputLabel: "esc")
            vm.setLayer("navigation")
            XCTAssertEqual(vm.layerRefreshInput, input)
        }
    }

    func testRecordingShiftOnNumberReplacesDefault() async throws {
        try await withBridge {
            let vm = mapper()
            let capture = StubCapture()
            vm.keyboardCapture = capture
            vm.setInputFromKeyClick(keyCode: 18, inputLabel: "1", outputLabel: "1")
            vm.startShiftedOutputRecording()
            await tab(capture)
            vm.stopRecording()
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
        }
    }

    func testShiftEditPreservesFolderCase() async throws {
        try await withBridge {
            let vm = mapper()
            let folder = KeyAction.openFolder(path: "/Applications/Utilities", name: nil)
            let rule = CustomRule(input: "f", action: folder)
            _ = await coordinator.saveCustomRule(rule, skipReload: false)
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: folder.outputString)
            vm.presetRuleID = rule.id
            XCTAssertFalse(vm.canUseShiftedOutput)
            vm.selectOutputKeystroke("b", shifted: true)
            XCTAssertNil(vm.pendingCaptureSave)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(rules.first?.action, folder)
            XCTAssertNil(rules.first?.shiftedOutput)
        }
    }

    func testInactiveHoldRemovalSelectsSurvivorAndOffersUndoOnly() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let id = try XCTUnwrap(rules.first?.id)
            _ = await coordinator.ruleCollectionsManager.toggleCustomRule(id: id, isEnabled: false)
            let active = CustomRule(input: "f", action: .keystroke(key: "b"))
            _ = await coordinator.saveCustomRule(active, skipReload: false)
            vm.presetRuleID = id
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            var undo: RuleCollectionsManager.RemapUndo?
            vm.onRemapApplied = { code, _, applied in
                XCTAssertNil(code)
                undo = applied
            }
            _ = await vm.removeBehavior(.hold, kanataManager: coordinator)
            XCTAssertNotNil(undo)
            XCTAssertEqual(vm.presetRuleID, active.id)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "b")
            vm.onRemapApplied = nil
            vm.holdAction = "lalt"
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "b"))
        }
    }

    func testInactiveSaveOffersUndoWithoutHighlight() async throws {
        try await withBridge {
            let vm = mapper()
            let off = CustomRule(input: "f", action: .keystroke(key: "a"), isEnabled: false)
            _ = await coordinator.saveCustomRule(off, skipReload: false)
            vm.presetRuleID = off.id
            var undo: RuleCollectionsManager.RemapUndo?
            vm.onRemapApplied = { code, _, applied in
                XCTAssertNil(code)
                undo = applied
            }
            await vm.save(kanataManager: coordinator)
            XCTAssertNotNil(undo)
            XCTAssertEqual(rules.first?.isEnabled, false)
        }
    }

    func testClearShiftPreservesNavigationIdentity() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            vm.setLayer("navigation")
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f", shiftedOutputKey: "tab")
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.count, 2)
            vm.removeShiftVariant()
            await vm.pendingCaptureSave?.value
            let navigation = try XCTUnwrap(rules.first { $0.targetLayer == .navigation })
            XCTAssertEqual(navigation.action, .keystroke(key: "f"))
            XCTAssertNil(navigation.shiftedOutput)
            XCTAssertEqual(rules.first { $0.targetLayer == .base }?.action, .keystroke(key: "esc"))
        }
    }

    func testConsecutiveScopedSelectionsNeverOfferGlobalPaste() {
        for code: UInt16 in [3, 4] {
            let request: [AnyHashable: Any] = ["keyCode": code, "appBundleId": "test.editor"]
            XCTAssertNil(LiveKeyboardOverlayController.assignmentSelection(request))
            XCTAssertEqual(LiveKeyboardOverlayController.assignmentSelection(["keyCode": code]), code)
        }
    }

    func testIdleAppSelectionLoadsEachOverride() {
        let vm = mapper()
        vm.appsWithCurrentKeyMapping = ["b", "c"].map { key in
            AppKeymap(bundleIdentifier: "test." + key, displayName: key, overrides: [
                AppKeyOverride(inputKey: "f", action: .keystroke(key: key))
            ])
        }
        for key in ["b", "c"] {
            vm.selectAppScope(AppConditionInfo(bundleIdentifier: "test." + key, displayName: key, icon: NSImage()))
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, key)
            XCTAssertNil(vm.assignmentKeyCode)
        }
    }

    func testRefreshingIndicatorsCannotAuthorizeReplacingANewOverride() {
        let vm = mapper()
        vm.selectAppScope(AppConditionInfo(bundleIdentifier: "test.app", displayName: "Test", icon: NSImage()))
        var other = AppKeymap(bundleIdentifier: "test.app", displayName: "Test", overrides: [
            AppKeyOverride(inputKey: "f", action: .keystroke(key: "a"))
        ])
        vm.appsWithCurrentKeyMapping = [other]
        XCTAssertThrowsError(try MapperViewModel.replaceOverride("f", action: .keystroke(key: "b"),
                                                                 expected: vm.expectedAppOverrides, in: &other))
        XCTAssertEqual(other.overrides.first?.action, .keystroke(key: "a"))
    }

    func testDiscardPartialInputKeepsOriginalRuleAndHold() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            vm.keyboardCapture = StubCapture()
            vm.startInputRecording()
            vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "g", modifiers: [], keyCode: 5)], captureMode: .single)
            vm.inputKeyCode = 5
            vm.inputLabel = "G"
            vm.updateRecordedOutput(5, mapping: nil)
            vm.discardRecording()
            XCTAssertEqual(vm.currentInputKanataString(), "f")
            XCTAssertEqual(vm.inputKeyCode, 3)
            XCTAssertEqual(vm.holdAction, "lctl")
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
            XCTAssertTrue(vm.loadedRuleIsCurrent(coordinator))
        }
    }

    func testOnlyInferredAppsFollowForegroundChanges() {
        let vm = mapper()
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.editor"
        vm.applyRecordedAppScope(info)
        XCTAssertTrue(vm.acceptsLayerRefresh)
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.second", displayName: "Second", icon: NSImage())
        XCTAssertFalse(vm.acceptsLayerRefresh)
    }

    func testBackToChoicesCancelsQueuedRecording() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        let (gate, release) = AsyncStream<Void>.makeStream()
        vm.pendingCaptureSave = Task { for await _ in gate {
            break
        } }
        vm.toggleInputRecording()
        let start = vm.pendingRecordingStart
        XCTAssertNotNil(start)
        XCTAssertFalse(vm.acceptsLayerRefresh)
        vm.stopKeyCapture()
        release.finish()
        await start?.value
        XCTAssertFalse(vm.isRecordingInput)
        XCTAssertNil(capture.deliver)
    }

    func testSwitchingAppCancelsPendingOutput() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.first", displayName: "First", icon: NSImage())
        vm.startOutputRecording()
        await tab(capture)
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.second", displayName: "Second", icon: NSImage())
        XCTAssertFalse(vm.isRecordingOutput)
        XCTAssertNil(vm.finalizeTimer)
        XCTAssertNotEqual(vm.outputSequence?.keys.first?.baseKey, "tab")
        XCTAssertNil(vm.pendingCaptureSave)
        vm.stopRecording(replacingOutput: true)
    }

    func testNavigationProtectsExplicitKeysButInheritsOtherAppOverrides() {
        var navigation = CustomRule(input: "f", action: .keystroke(key: "left"))
        navigation.targetLayer = .navigation
        let base = CustomRule(input: "a", action: .keystroke(key: "b"))
        let layer = navigation.targetLayer.kanataName
        let keys = KeyboardVisualizationViewModel.explicitLayerKeys(layer, rules: [navigation, base], collections: [])
        XCTAssertTrue(keys.contains(3))
        XCTAssertFalse(keys.contains(0))
        XCTAssertTrue(KeyboardVisualizationViewModel.explicitLayerKeys("base", rules: [navigation, base], collections: []).isEmpty)
        navigation.isEnabled = false
        XCTAssertTrue(KeyboardVisualizationViewModel.explicitLayerKeys(layer, rules: [navigation], collections: []).isEmpty)
    }

    func testSwitchingToDoubleTapCommitsTapFirst() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
            XCTAssertTrue(vm.beginBehaviorSelection(.multiTap(2), from: .tap, shifted: false))
            vm.toggleMultiTapRecording(for: 2)
            await vm.pendingRecordingStart?.value
            await vm.pendingCaptureSave?.value
            XCTAssertTrue(vm.isRecordingDoubleTap)
            XCTAssertEqual(rules.first?.action, .keystroke(key: "tab"))
            vm.stopMultiTapSequenceCapture(finalize: false)
        }
    }

    func testMovingFromTapToHoldKeepsCapturedOutput() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "tab", modifiers: [], keyCode: 48)], captureMode: .sequence))
            XCTAssertTrue(vm.beginBehaviorSelection(.hold, from: .tap, shifted: false))
            vm.setAddedAction("lctl", for: .hold)
            await vm.pendingCaptureSave?.value
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "tab"))
            XCTAssertEqual(vm.holdAction, "lctl")
        }
    }

    func testUndoRestoresGlobalPresetTapUnderAppOverride() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            vm.presetRuleID = try XCTUnwrap(rules.first?.id)
            var undo: RuleCollectionsManager.RemapUndo?
            vm.onRemapApplied = { _, _, result in undo = result }
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            let change = try XCTUnwrap(undo)
            let restored = await coordinator.ruleCollectionsManager.undoRemap(change)
            XCTAssertTrue(restored)
            XCTAssertTrue(try vm.keepsPresetDuringRefresh(XCTUnwrap(rules.first), overrideBundleID: "test.editor"))
            vm.reloadAfterUndo(change, manager: coordinator)
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
        }
    }

    func testClearingShiftLeavesExistingHold() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            coordinator.ruleCollectionsManager.customRules[0].shiftedOutput = "tab"
            try await persistFixture()
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            vm.removeShiftVariant()
            await vm.pendingCaptureSave?.value
            XCTAssertNil(rules.first?.shiftedOutput)
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "esc"))
            XCTAssertEqual(vm.holdAction, "lctl")
        }
    }

    func testBehaviorSaveWaitsForPendingTap() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let (gate, release) = AsyncStream<Void>.makeStream()
            let manager = coordinator!
            let replacement = manager.makeCustomRule(input: "f", output: "tab", layer: .base)
            vm.pendingCaptureSave = Task {
                for await _ in gate {
                    break
                }
                if await manager.saveCustomRule(replacement, skipReload: false) { vm.loadedRule = replacement }
            }
            let pending = vm.pendingCaptureSave
            vm.holdAction = "lctl"
            let save = vm.queueBehaviorSave(kanataManager: manager)
            await Task.yield()
            release.finish()
            await save.value
            await pending?.value
            XCTAssertEqual(rules.first?.behavior?.tapAction, .keystroke(key: "tab"))
        }
    }

    func testReplacingShiftedRuleWithAppDropsShift() async throws {
        try await withBridge {
            let vm = mapper()
            vm.applyShiftedOutputPreset("tab")
            await vm.save(kanataManager: coordinator)
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            vm.presetRuleID = rules.first?.id
            vm.selectedApp = AppLaunchInfo(name: "Calendar", bundleIdentifier: "com.apple.iCal", icon: NSImage())
            await vm.saveAppLaunchMapping(kanataManager: coordinator)
            XCTAssertNil(rules.first?.shiftedOutput)
        }
    }

    func testHeldLayerUsesSeparateRuleAfterTurnOff() throws {
        let manager = coordinator.ruleCollectionsManager
        let off = CustomRule(input: "f", action: .keystroke(key: "b"), isEnabled: false)
        manager.customRules = [off]
        let prepared = try XCTUnwrap(manager.prepareHoldLayerRemap(input: "f", source: .base, target: .navigation, fallbackTap: .keystroke(key: "f")))
        XCTAssertNotEqual(prepared.rule.id, off.id)
        XCTAssertNil(manager.prepareHoldLayerRemap(input: "f", source: .base, target: .navigation, fallbackTap: .keystroke(key: "f"), ruleID: off.id))
    }

    func testRejectedTapBlocksQueuedHold() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            vm.pendingCaptureSave = Task {
                vm.statusIsError = true
                vm.statusMessage = "Tap rejected"
            }
            vm.holdAction = "lctl"
            await vm.queueBehaviorSave(kanataManager: coordinator).value
            XCTAssertEqual(vm.statusMessage, "Tap rejected")
            XCTAssertNil(rules.first?.behavior)
        }
    }

    func testStaleMutationDoesNotRecreateOrDeleteChangedRules() async throws {
        try await withBridge {
            let manager = coordinator.ruleCollectionsManager
            let initial = CustomRule(input: "f", action: .keystroke(key: "b"))
            _ = await manager.saveCustomRule(initial)
            await manager.removeCustomRule(id: initial.id)
            var edit = initial
            edit.action = .keystroke(key: "esc")
            let result = await manager.saveRemap(edit, expected: initial)
            XCTAssertFalse(result.saved)
            XCTAssertTrue(rules.isEmpty)
            let retry = await manager.saveCustomRule(edit, expected: initial)
            XCTAssertFalse(retry)
            var scoped = initial
            scoped.deviceOverrides = [DeviceKeyOverride(deviceHash: "test", output: .keystroke(key: "a"), behavior: nil)]
            _ = await manager.saveCustomRule(scoped)
            XCTAssertEqual(rules.first?.deviceOverrides?.count, 1)
            await manager.removeCustomRule(id: initial.id, expected: initial)
            XCTAssertEqual(rules.first?.deviceOverrides?.count, 1)
        }
    }

    func testRemovalRefusesConcurrentDisable() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            let rule = try XCTUnwrap(rules.first)
            let manager = coordinator.ruleCollectionsManager
            _ = await manager.toggleCustomRule(id: rule.id, isEnabled: false)
            let outcome = await manager.removeBehavior(.hold, input: "f", layer: .base, ruleID: rule.id)
            XCTAssertEqual(outcome.result, .failed)
            XCTAssertNotNil(rules.first?.behavior)
        }
    }

    func testAssignmentEditsAfterReassignment() async throws {
        try await withBridge {
            let manager = coordinator.ruleCollectionsManager
            let off = CustomRule(input: "f", action: .keystroke(key: "b"), isEnabled: false)
            let active = CustomRule(input: "f", action: .keystroke(key: "esc"))
            let other = CustomRule(input: "g", action: .keystroke(key: "tab"))
            for rule in [off, active, other] {
                _ = await manager.saveCustomRule(rule)
            }
            let copied = try XCTUnwrap(RuleCollectionsManager.assignmentRule(input: "f", layer: .base, in: rules))
            XCTAssertEqual(copied.id, active.id)
            let swap = await manager.editAssignments(.swap("f", "g"), layer: .base)
            XCTAssertTrue(swap.saved)
            XCTAssertEqual(rules.first(where: { $0.id == active.id })?.action, other.action)
            let paste = try await manager.editAssignments(.paste(XCTUnwrap(KeyAssignment(rule: copied)), "f"), layer: .base)
            XCTAssertTrue(paste.saved)
            XCTAssertEqual(rules.first(where: { $0.id == active.id })?.action, active.action)
            XCTAssertEqual(rules.first(where: { $0.id == off.id })?.action, off.action)
        }
    }

    func testConcurrentCreationRejectsStaleNewRemap() async throws {
        try await withBridge {
            let manager = coordinator.ruleCollectionsManager
            let other = CustomRule(input: "f", action: .keystroke(key: "b"))
            _ = await manager.saveCustomRule(other)
            let stale = CustomRule(input: "f", action: .keystroke(key: "esc"))
            let result = await manager.saveRemap(stale, expected: nil)
            XCTAssertFalse(result.saved)
            XCTAssertEqual(rules.map(\.id), [other.id])
            XCTAssertEqual(rules.first?.isEnabled, true)
        }
    }

    func testOutputSurvivesImmediateInputRecordingAndCancel() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let capture = StubCapture()
            vm.keyboardCapture = capture
            vm.startOutputRecording()
            await tab(capture)
            vm.toggleInputRecording()
            await vm.pendingRecordingStart?.value
            XCTAssertTrue(vm.isRecordingInput)
            vm.stopRecording()
            XCTAssertEqual(vm.currentInputKanataString(), "f")
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "tab")
            XCTAssertEqual(rules.first?.action, .keystroke(key: "tab"))
        }
    }

    func testSelectionDuringResetIsPreserved() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            coordinator.ruleCollectionsManager.onRulesChanged = {
                vm.setInputFromKeyClick(keyCode: 38, inputLabel: "j", outputLabel: "j")
                return ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied)
            }
            await vm.resetAllToDefaults(kanataManager: coordinator)
            XCTAssertTrue(rules.isEmpty)
            XCTAssertEqual(vm.currentInputKanataString(), "j")
            coordinator.ruleCollectionsManager.onRulesChanged = nil
        }
    }

    func testTapChangeCannotOverwriteNewerHoldInOpenEditor() async throws {
        try await withBridge {
            let vm = mapper()
            vm.holdAction = "lctl"
            await vm.save(kanataManager: coordinator)
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            let second = mapper()
            second.loadBehaviorFromExistingRule(kanataManager: coordinator)
            second.holdAction = "lalt"
            await second.save(kanataManager: coordinator)
            let newer = rules
            XCTAssertNotEqual(vm.holdAction, second.holdAction)
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules, newer)
            XCTAssertTrue(vm.statusIsError)
        }
    }

    func testVacantEditorDoesNotAdoptAnotherWritersRule() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            let other = mapper()
            other.holdAction = "lctl"
            await other.save(kanataManager: coordinator)
            let original = rules
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules, original)
            XCTAssertTrue(vm.statusIsError)
        }
    }

    func testAppChosenDuringInputRecordingStaysExplicit() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        vm.startInputRecording()
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.editor", displayName: "Editor", icon: NSImage())
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .sequence)
        vm.updateRecordedOutput(3, mapping: nil)
        vm.stopRecording()
        XCTAssertEqual(vm.selectedAppCondition?.bundleIdentifier, "test.editor")
    }

    func testResetRetainsVacancyUntilNextSelection() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let reset = try XCTUnwrap(vm.revertToKeystroke())
            let removed = await reset.value
            XCTAssertTrue(removed)
            XCTAssertTrue(rules.isEmpty)
            let other = mapper()
            other.holdAction = "lctl"
            await other.save(kanataManager: coordinator)
            let original = rules
            XCTAssertEqual(original.count, 1)
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules, original)
            XCTAssertTrue(vm.statusIsError)
        }
    }

    func testConcurrentCreationCannotAcquireHeldLayer() async throws {
        try await withBridge {
            let vm = mapper(output: "f")
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            let other = mapper()
            await other.save(kanataManager: coordinator)
            XCTAssertNil(vm.prepareHeldLayer(manager: coordinator, target: .navigation, info: nil))
        }
    }

    func testPowerButtonRefusesChangedRule() async throws {
        try await withBridge {
            let manager = coordinator.ruleCollectionsManager
            let initial = CustomRule(input: "f", action: .keystroke(key: "tab"))
            var newer = initial
            newer.action = .keystroke(key: "esc")
            _ = await manager.saveCustomRule(newer)
            let result = await manager.toggleCustomRule(id: initial.id, isEnabled: false, expected: initial)
            XCTAssertEqual(result?.success, false)
            XCTAssertEqual(rules.first?.isEnabled, true)
        }
    }

    func testSequenceHasNoSingleAssignmentTarget() {
        let vm = mapper()
        XCTAssertEqual(vm.assignmentKeyCode, 3)
        for input in ["f g", "C-f"] {
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: input, outputLabel: "b")
            XCTAssertNil(vm.assignmentKeyCode)
        }
    }

    func testNextCaptureDoesNotReuseInferredScope() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.first"
        vm.startInputRecording()
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
        vm.updateRecordedOutput(3, mapping: ("base", info))
        vm.stopRecording()
        XCTAssertNotNil(vm.selectedAppCondition)
        vm.startInputRecording()
        vm.inputKeyCode = 5
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "g", modifiers: [], keyCode: 5)], captureMode: .single)
        vm.updateRecordedOutput(5, mapping: nil)
        vm.stopRecording()
        XCTAssertNil(vm.selectedAppCondition)
    }

    func testStaleAppOverrideEditsRejectReplacementAndDeletion() {
        let old = AppKeyOverride(inputKey: "f", action: .keystroke(key: "x"))
        let other = AppKeyOverride(inputKey: "f", action: .keystroke(key: "y"))
        for overrides in [[other], []] {
            var map = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: overrides)
            XCTAssertThrowsError(try MapperViewModel.replaceOverride("f", action: .keystroke(key: "b"), expected: [old], in: &map))
            XCTAssertEqual(map.overrides, overrides)
        }
    }

    func testExplicitRecordedKeyUsesOtherAppsOverride() {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        let original = AppKeyOverride(inputKey: "f", action: .keystroke(key: "b"))
        vm.appsWithCurrentKeyMapping = [AppKeymap(bundleIdentifier: "test.second", displayName: "Second", overrides: [original])]
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.second", displayName: "Second", icon: NSImage())
        var info = LayerKeyInfo.mapped(displayLabel: "C", outputKey: "c", outputKeyCode: 8)
        info.overrideBundleID = "test.first"
        vm.startInputRecording()
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
        vm.updateRecordedOutput(3, mapping: ("base", info))
        vm.finalizeCapture()
        XCTAssertEqual(vm.appPresetOverride, original)
        XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "b")
    }

    func testRecordingExistingAppInputKeepsOriginalOverride() throws {
        let vm = mapper()
        vm.keyboardCapture = StubCapture()
        let original = AppKeyOverride(inputKey: "f", action: .keystroke(key: "b"))
        var map = AppKeymap(bundleIdentifier: "test.first", displayName: "First", overrides: [original])
        var info = LayerKeyInfo.mapped(displayLabel: "B", outputKey: "b", outputKeyCode: 11)
        info.overrideBundleID = "test.first"
        info.appOverride = original
        vm.startInputRecording()
        vm.inputKeyCode = 3
        vm.inputSequence = KeySequence(keys: [KeyPress(baseKey: "f", modifiers: [], keyCode: 3)], captureMode: .single)
        vm.updateRecordedOutput(3, mapping: ("base", info))
        vm.finalizeCapture()
        let loaded = try XCTUnwrap(vm.appPresetOverride)
        try MapperViewModel.replaceOverride("f", action: .keystroke(key: "c"), expected: [loaded], in: &map)
        XCTAssertEqual(map.overrides.first?.action, .keystroke(key: "c"))
    }

    func testBlockedMapperDiscardsPendingOutputAndLateKeys() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let capture = StubCapture()
            vm.keyboardCapture = capture
            vm.startOutputRecording()
            await tab(capture)
            vm.discardRecording()
            await tab(capture)
            await vm.pendingCaptureSave?.value
            XCTAssertFalse(vm.isRecordingOutput)
            XCTAssertNil(vm.finalizeTimer)
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
        }
    }

    func testPendingPresetChecksOriginalVersion() throws {
        let vm = mapper()
        let original = CustomRule(input: "f", action: .keystroke(key: "b"))
        var newer = original
        newer.action = .keystroke(key: "c")
        let info = try XCTUnwrap(MapperDrawerSelectionRequest.preset(original))
        coordinator.ruleCollectionsManager.customRules = [original]
        XCTAssertTrue(vm.acceptsDrawerPreset(info))
        coordinator.ruleCollectionsManager.customRules = [newer]
        XCTAssertFalse(vm.acceptsDrawerPreset(info))
        coordinator.ruleCollectionsManager.customRules = []
        XCTAssertFalse(vm.acceptsDrawerPreset(info))
    }

    func testContextResetCanReassignSameKey() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let rule = try XCTUnwrap(rules.first)
            vm.presetRuleID = rule.id
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            await coordinator.removeCustomRule(withID: rule.id, expected: rule)
            vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertNil(vm.presetRuleID)
            XCTAssertTrue(vm.loadedVacancy)
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules.first?.action, .keystroke(key: "b"))
        }
    }

    func testShiftResetOptionWhileEditingTap() {
        XCTAssertEqual(OverlayMapperSection.individualResetSlot(.tap, mode: .shifted, customShift: true), .shift)
        XCTAssertNil(OverlayMapperSection.individualResetSlot(.tap, mode: .default, customShift: true))
        XCTAssertNil(OverlayMapperSection.individualResetSlot(.tap, mode: .shifted, customShift: false))
    }

    func testExtendingMuteIntoASequenceKeepsCustomShift() async throws {
        try await withBridge {
            let vm = mapper()
            vm.applyShiftedOutputPreset("tab")
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            let mute = KeyPress(baseKey: "mute", modifiers: [], keyCode: 1007)
            vm.applyCapturedOutput(KeySequence(keys: [mute], captureMode: .single))
            XCTAssertNotNil(vm.selectedSystemAction)
            vm.applyCapturedOutput(KeySequence(keys: [mute, KeyPress(baseKey: "b", modifiers: [], keyCode: 11)], captureMode: .sequence))
            XCTAssertNil(vm.selectedSystemAction)
            XCTAssertEqual(vm.currentShiftedOutputKanataString(), "tab")
            vm.discardRecording()
        }
    }

    func testDiscardMuteRestoresShiftAndTap() async throws {
        try await withBridge {
            let vm = mapper()
            vm.applyShiftedOutputPreset("tab")
            await vm.save(kanataManager: coordinator)
            vm.keyboardCapture = StubCapture()
            vm.startOutputRecording()
            vm.applyCapturedOutput(KeySequence(keys: [KeyPress(baseKey: "mute", modifiers: [], keyCode: 1007)], captureMode: .single))
            vm.discardRecording()
            XCTAssertEqual(vm.currentShiftedOutputKanataString(), "tab")
            XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
            vm.selectOutputKeystroke("b")
            await vm.pendingCaptureSave?.value
            XCTAssertEqual(rules.first?.shiftedOutput, "tab")
            XCTAssertEqual(rules.first?.action, .keystroke(key: "b"))
        }
    }

    func testInterruptedNumberShiftRestoresSystemDefault() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.setInputFromKeyClick(keyCode: 18, inputLabel: "1", outputLabel: "1")
        vm.startShiftedOutputRecording()
        await tab(capture)
        vm.discardRecording()
        XCTAssertTrue(vm.isShiftedOutputDefault)
        XCTAssertNil(vm.currentShiftedOutputKanataString())
    }

    func testMultiTapRestartRejectsOldCallback() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.toggleMultiTapRecording(for: 2)
        let old = capture.deliver
        vm.stopMultiTapSequenceCapture(finalize: false)
        vm.toggleMultiTapRecording(for: 2)
        old?(KeySequence(keys: [KeyPress(baseKey: "escape", modifiers: [], keyCode: 53)], captureMode: .single))
        await tab(capture)
        for _ in 0 ..< 100 where vm.multiTapPendingSequence == nil {
            await Task.yield()
        }
        XCTAssertTrue(vm.isRecordingDoubleTap)
        XCTAssertNotNil(vm.multiTapPendingSequence)
        vm.stopMultiTapSequenceCapture(finalize: false)
    }

    func testComboRemovalKeepsStoredTap() async throws {
        try await withBridge {
            var existing = CustomRule(input: "f", action: .keystroke(key: "esc"))
            existing.behavior = .chord(ChordBehavior(keys: ["f", "g"], output: .keystroke(key: "tab")))
            coordinator.ruleCollectionsManager.customRules = [existing]
            try await persistFixture()
            let vm = mapper()
            vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(vm.comboKeys, ["g"])
            let reset = try XCTUnwrap(vm.removeCombo())
            let saved = await reset.value
            XCTAssertTrue(saved)
            XCTAssertNil(rules.first?.behavior)
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertTrue(vm.comboKeys.isEmpty)
        }
    }

    func testDisabledTapIsNotRestoredByAddingHold() {
        let vm = mapper(output: "f")
        coordinator.ruleCollectionsManager.customRules = [
            CustomRule(input: "f", action: .keystroke(key: "b"), isEnabled: false)
        ]
        vm.setAddedAction("lctl", for: .hold)
        XCTAssertEqual(vm.tapOutput(keepingStoredTap: true, kanataManager: coordinator), "f")
    }

    func testAppPresetDoesNotLoadGlobalShift() {
        let vm = mapper()
        coordinator.ruleCollectionsManager.customRules = [
            CustomRule(input: "f", action: .keystroke(key: "b"), shiftedOutput: "tab")
        ]
        vm.selectedAppCondition = AppConditionInfo(bundleIdentifier: "test.editor", displayName: "Editor", icon: NSImage())
        vm.loadBehaviorFromExistingRule(kanataManager: coordinator)
        XCTAssertNil(vm.shiftedOutputLabel)
        XCTAssertFalse(vm.hasShiftedOutputConfigured)
    }

    func testPresetSelectsDisplayedLayerWithoutChangingLiveLayer() throws {
        let keyboard = KeyboardVisualizationViewModel()
        keyboard.updateLayer("base")
        let vm = mapper()
        let rule = CustomRule(input: "f", action: .keystroke(key: "b"), targetLayer: .navigation)
        let payload = try XCTUnwrap(MapperDrawerSelectionRequest.preset(rule))
        let layer = try XCTUnwrap(payload["layer"] as? String)
        vm.selectDrawerLayer(layer) { keyboard.selectEditingLayer($0) }
        XCTAssertEqual(keyboard.currentLayerName, vm.currentLayer)
        XCTAssertEqual(keyboard.liveLayerName, "base")
        keyboard.selectEditingLayer(nil)
        XCTAssertEqual(keyboard.currentLayerName, "base")
    }

    // MARK: - Choosing an action from the picker

    func testAPickedHoldActionLeavesTapAloneAndReloads() async throws {
        try await withBridge {
            let vm = mapper()
            await vm.save(kanataManager: coordinator)
            let open = KeyAction.openURL("https://example.com").kanataOutput

            vm.setAddedAction(open, for: .hold)
            XCTAssertEqual(vm.committedBehaviorCaptures, 1)
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)

            XCTAssertEqual(rules.count, 1, vm.statusMessage ?? "")
            XCTAssertEqual(rules.first?.action, .keystroke(key: "esc"))
            XCTAssertTrue(config.contains(open), config)
            vm.holdAction = ""
            vm.reloadStoredBehavior(kanataManager: coordinator)
            XCTAssertEqual(vm.holdAction, open)
        }
    }

    func testURLAfterLeavingEmptyHoldSavesAndReloads() async throws {
        try await withBridge {
            let vm = mapper()
            vm.outputPickerTarget = .hold
            vm.showURLInputDialog()
            vm.urlInputText = "https://example.com"
            vm.submitURL()
            XCTAssertTrue(vm.beginBehaviorSelection(.hold, from: .tap, shifted: false))
            XCTAssertTrue(vm.behaviorCaptureIsCurrent)
            if vm.behaviorCaptureIsCurrent { await vm.save(kanataManager: coordinator, keepingStoredTap: true) }
            let reopened = mapper()
            reopened.loadBehaviorFromExistingRule(kanataManager: coordinator)
            XCTAssertEqual(reopened.holdAction, KeyAction.openURL("https://example.com").kanataOutput)
        }
    }

    func testPlainTapSelectionLeavesShift() {
        let vm = mapper()
        XCTAssertTrue(vm.beginBehaviorSelection(.tap, from: .tap, shifted: true))
    }

    func testResetAllKeepsDisplayedLayer() async throws {
        try await withBridge {
            let vm = mapper()
            vm.setLayer("navigation")
            await vm.resetAllToDefaults(kanataManager: coordinator)
            XCTAssertEqual(vm.currentLayer, "navigation")
        }
    }

    func testAPickedURLGoesToTheRowThePickerWasOpenedFor() {
        let vm = mapper()
        vm.outputPickerTarget = .multiTap(2)
        vm.showURLInputDialog()
        vm.urlInputText = "https://example.com"
        vm.submitURL()

        XCTAssertFalse(vm.showingURLDialog)
        XCTAssertNil(vm.selectedURL)
        XCTAssertEqual(vm.outputSequence?.keys.first?.baseKey, "esc")
        XCTAssertEqual(vm.addedAction(for: .multiTap(2)), KeyAction.openURL("https://example.com").kanataOutput)
    }

    func testAnActionTapKeepsItsActionWhenHoldIsAdded() async throws {
        try await withBridge {
            let vm = mapper()
            vm.selectedFolder = (path: "/Applications", name: nil)
            vm.outputSequence = nil
            await vm.saveFolderMapping(kanataManager: coordinator)
            let open = KeyAction.openFolder(path: "/Applications", name: nil).kanataOutput

            vm.setAddedAction("lctl", for: .hold)
            await vm.save(kanataManager: coordinator, keepingStoredTap: true)

            guard case let .dualRole(dualRole) = rules.first?.behavior else {
                return XCTFail(vm.statusMessage ?? "no hold saved")
            }
            XCTAssertEqual(dualRole.tapAction.kanataOutput, open)
            XCTAssertEqual(dualRole.holdAction, .keystroke(key: "lctl"))
        }
    }

    func testChangingTapToAnActionKeepsHoldAndMultiTap() async throws {
        try await withBridge {
            for behavior in [AddedBehavior.hold, .multiTap(2)] {
                let vm = mapper()
                vm.setAddedAction(behavior == .hold ? "lctl" : "tab", for: behavior)
                await vm.save(kanataManager: coordinator)
                XCTAssertNotNil(rules.first?.behavior, vm.statusMessage ?? "")

                vm.selectedURL = "https://example.com"
                vm.outputSequence = nil
                await vm.saveURLMapping(kanataManager: coordinator)

                XCTAssertEqual(rules.count, 1)
                let saved = try XCTUnwrap(rules.first?.behavior)
                XCTAssertEqual(saved.tapAction, .openURL("https://example.com"))
                vm.reloadStoredBehavior(kanataManager: coordinator)
                XCTAssertEqual(vm.addedAction(for: behavior), behavior == .hold ? "lctl" : "tab")
                await coordinator.clearAllCustomRules()
            }
        }
    }

    func testPickedActionsReadByName() {
        XCTAssertEqual(MapperBehaviorRows.label(for: ""), "")
        XCTAssertEqual(MapperBehaviorRows.label(for: "lctl"), "⌃")
        XCTAssertFalse(MapperBehaviorRows.label(for: KeyAction.openURL("https://example.com").kanataOutput).contains("push-msg"))
    }

    /// Finder is on every Mac; an app that is gone keeps its saved name.
    func testPickedAppsReadByNameWithTheirIcon() {
        let finder = "(push-msg \"launch:com.apple.finder\")"
        XCTAssertEqual(MapperBehaviorRows.label(for: finder), "Finder")
        XCTAssertNotNil(MapperBehaviorRows.appIcon(for: finder))
        XCTAssertNil(MapperBehaviorRows.appIcon(for: "lctl"))
        XCTAssertEqual(KeyAction.rawKanata(finder).ruleListLabel, "Finder")
        let legend = KeycapActionLegend(trigger: .hold, action: .launchApp(name: "com.apple.finder", bundleId: "com.apple.finder"))
        XCTAssertTrue(legend.hoverLine.hasSuffix("Finder"))
        XCTAssertEqual(KeyAction.keystroke(key: "a").ruleListLabel, "A", "a key reads as its keycap does")
        XCTAssertEqual(MapperBehaviorRows.label(for: "(push-msg \"launch:com.example.gone\")"), "com.example.gone")
    }

    func testEscapeCancelsAMultiTapCapture() async {
        let vm = mapper()
        let capture = StubCapture()
        vm.keyboardCapture = capture
        vm.doubleTapAction = "tab"
        vm.toggleMultiTapRecording(for: 2)
        XCTAssertTrue(vm.isRecordingDoubleTap)

        capture.deliver?(KeySequence(keys: [KeyPress(baseKey: "escape", modifiers: [], keyCode: 53)], captureMode: .single))
        for _ in 0 ..< 100 where vm.isRecordingDoubleTap {
            await Task.yield()
        }

        XCTAssertFalse(vm.isRecordingDoubleTap)
        XCTAssertEqual(vm.doubleTapAction, "tab")
        XCTAssertEqual(vm.committedBehaviorCaptures, 0)
    }
}
