import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Capturing, cancelling and removing added behaviors

extension MapperViewModel {
    static var addedBehaviorScopeRefusal: String {
        String(localized: "Hold and multi-tap actions are only available for rules that apply everywhere.")
    }

    /// Record a Hold action. Escape or the timeout leaves the current one alone.
    func startHoldCapture() {
        stopRecording()
        stopAllRecording()
        isRecordingHold = true
        startSimpleKeyCapture { [weak self] keyName in
            self?.completeHoldCapture(keyName)
        }
    }

    func completeHoldCapture(_ keyName: String) {
        guard isRecordingHold else { return }
        holdAction = keyName
        isRecordingHold = false
        committedBehaviorCaptures += 1
    }

    /// Use a picked action for one added behavior. Tap and the other rows stay.
    func setAddedAction(_ action: String, for behavior: AddedBehavior) {
        stopRecording()
        stopAllRecording()
        guard selectedAppCondition == nil else {
            refuse(Self.addedBehaviorScopeRefusal)
            return
        }
        switch behavior {
        case .hold: holdAction = action
        case let .multiTap(count): setMultiTapAction(action, for: count)
        }
        committedBehaviorCaptures += 1
    }

    /// The saved Hold or multi-tap action, empty when the row has none yet.
    func addedAction(for behavior: AddedBehavior) -> String {
        switch behavior {
        case .hold: holdAction
        case let .multiTap(count): multiTapAction(for: count) ?? ""
        }
    }

    /// Put the key's saved Hold or multi-tap back on a rule rebuilt for a new tap.
    func keepAddedBehavior(in rule: inout CustomRule, kanataManager: RuntimeCoordinator) {
        guard selectedDeviceCondition == nil else { return }
        let stored = storedRule(kanataManager: kanataManager)
        let behavior = stored?.isEnabled == true ? stored?.behavior : packAnswer?.behavior
        rule.behavior = behavior?.replacingTap(with: KanataBehaviorRenderer.parseActionString(rule.action.kanataOutput))
    }

    /// What a single tap sends now. Editing another row passes the saved tap
    /// through untouched: the editor cannot show every kind of tap action.
    func tapOutput(keepingStoredTap: Bool, kanataManager: RuntimeCoordinator) -> String? {
        if keepingStoredTap, let stored = storedRule(kanataManager: kanataManager), stored.isEnabled, stored.deviceOverrides?.isEmpty != false {
            return (stored.behavior?.tapAction ?? stored.action).kanataOutput
        }
        if keepingStoredTap, let tap = packAnswer?.parts.first(where: { $0.trigger == .tap }) { return tap.action.kanataOutput }
        if let outputSequence {
            return outputSequence.isEmpty ? nil : convertSequenceToKanataFormat(outputSequence)
        }
        if let selectedApp { return selectedApp.kanataOutput }
        if let selectedSystemAction { return selectedSystemAction.kanataOutput }
        return selectedURL.map { KeyAction.openURL($0).kanataOutput }
    }

    /// Remove one added behavior from the saved rule, keeping Tap and the rest.
    /// Returns false when nothing changed; the status line then says why.
    @discardableResult
    func removeBehavior(_ behavior: AddedBehavior, kanataManager: RuntimeCoordinator) async -> Bool {
        guard !isSaving else { return false }
        let keyCode = inputKeyCode
        let layer = currentLayer
        let targetLayer = layerFromString(layer)
        let stored = storedRule(kanataManager: kanataManager)

        switch stored?.removing(behavior) ?? .notPresent {
        case .update, .delete:
            break
        case .notPresent:
            // Either an action that never saved, or one that no rule of ours holds.
            guard hasEditorAction(for: behavior) else {
                refuse(String(localized: "This action comes from a pack. Change it in the pack's settings."))
                return false
            }
            clearEditorAction(for: behavior)
            statusMessage = nil
            statusIsError = false
            return true
        case .blockedByLaterTap:
            refuse(Self.laterTapRefusal)
            return false
        case .managedElsewhere:
            refuse(String(localized: "This action comes from a pack. Change it in the pack's settings."))
            return false
        }
        guard let stored else { return false }

        isSaving = true
        defer { isSaving = false }
        // Clear first so a save started meanwhile cannot put the action back.
        let previous = EditorBehavior(advancedBehavior)
        clearEditorAction(for: behavior)

        let outcome = await kanataManager.rulesManager.removeBehavior(behavior, input: stored.input, layer: targetLayer)
        kanataManager.refreshRuleMappings()
        if let undo = outcome.undo, let keyCode {
            onRemapApplied?(keyCode, targetLayer.kanataName, undo)
        }

        let sameKey = inputKeyCode == keyCode && currentLayer == layer
        guard outcome.result == .removed || outcome.result == .notPresent else {
            if sameKey {
                previous.apply(to: advancedBehavior)
                refuse(outcome.result == .blockedByLaterTap
                    ? Self.laterTapRefusal
                    : String(localized: "Could not remove this action. Your current assignment was kept."))
            }
            return false
        }
        if sameKey {
            lastSavedRuleID = nil
            showTransientStatus(String(localized: "✓ Removed"))
        }
        return true
    }

    /// Show the behaviors that are saved now, after something other than the editor changed them.
    func reloadStoredBehavior(kanataManager: RuntimeCoordinator) {
        guard !advancedBehavior.isAnyRecording else { return }
        EditorBehavior().apply(to: advancedBehavior)
        advancedBehavior.macroBehavior = nil
        advancedBehavior.comboKeys = []
        advancedBehavior.comboOutput = ""
        packAnswer = nil
        isQuickChange = false
        loadBehaviorFromExistingRule(kanataManager: kanataManager)
    }

    /// Start a change from what the key does now: nothing, the person's rule, or a pack's
    /// tap and hold, so that changing one part keeps the other.
    func startChange(from answer: KeyAnswer?, kanataManager: RuntimeCoordinator) {
        stopRecording()
        stopAllRecording()
        EditorBehavior().apply(to: advancedBehavior)
        advancedBehavior.macroBehavior = nil
        advancedBehavior.comboKeys = []
        advancedBehavior.comboOutput = ""
        packAnswer = nil
        isQuickChange = true
        selectedAppCondition = nil
        selectedDeviceCondition = nil
        switch answer?.source {
        case nil:
            clearShiftedOutput()
        case .rule:
            loadBehaviorFromExistingRule(kanataManager: kanataManager)
        case .collection:
            packAnswer = answer
            if let behavior = answer?.behavior { load(behavior, for: currentInputKanataString() ?? "") }
        }
    }

    /// The key's tap and hold before this change: the person's rule, or the pack's.
    func savedDualRole(kanataManager: RuntimeCoordinator) -> DualRoleBehavior? {
        let stored = storedRule(kanataManager: kanataManager)
        let behavior = stored?.isEnabled == true ? stored?.behavior : packAnswer?.behavior
        guard case let .dualRole(dualRole) = behavior else { return nil }
        return dualRole
    }

    static var laterTapRefusal: String {
        String(localized: "Remove the higher tap count first.")
    }

    private func refuse(_ message: String) {
        statusMessage = message
        statusIsError = true
    }

    /// The rule the editor loaded for this key, by either name the key can be saved under.
    func storedRule(kanataManager: RuntimeCoordinator) -> CustomRule? {
        let layer = layerFromString(currentLayer)
        let names = [inputKeyCode.map { OverlayKeyboardView.keyCodeToKanataName($0) }, currentInputKanataString()]
        for name in names.compactMap({ $0 }) {
            if let rule = kanataManager.getCustomRule(forInput: name, layer: layer) { return rule }
        }
        return nil
    }

    private func hasEditorAction(for behavior: AddedBehavior) -> Bool {
        switch behavior {
        case .hold: !holdAction.isEmpty
        case let .multiTap(count): multiTapAction(for: count) != nil
        }
    }

    private func clearEditorAction(for behavior: AddedBehavior) {
        switch behavior {
        case .hold:
            holdAction = ""
            holdBehavior = .basic
            customTapKeysText = ""
            holdTimeout = 200
        case let .multiTap(count):
            clearMultiTapAction(for: count)
        }
        if !advancedBehavior.hasAdvancedConfig { tapTimeout = 200 }
    }

    /// The Hold and multi-tap fields of the editor, to put back when a removal fails.
    @MainActor
    private struct EditorBehavior {
        var holdAction = ""
        var holdBehavior = HoldBehaviorType.basic
        var customTapKeysText = ""
        var doubleTapAction = ""
        var laterTaps: [(label: String, action: String, isRecording: Bool)] = []
        var tapTimeout = 200
        var holdTimeout = 200

        init() {}

        init(_ editor: AdvancedBehaviorManager) {
            holdAction = editor.holdAction
            holdBehavior = editor.holdBehavior
            customTapKeysText = editor.customTapKeysText
            doubleTapAction = editor.doubleTapAction
            laterTaps = editor.tapDanceSteps
            tapTimeout = editor.tapTimeout
            holdTimeout = editor.holdTimeout
        }

        func apply(to editor: AdvancedBehaviorManager) {
            editor.holdAction = holdAction
            editor.holdBehavior = holdBehavior
            editor.customTapKeysText = customTapKeysText
            editor.doubleTapAction = doubleTapAction
            editor.tapDanceSteps = laterTaps
            editor.tapTimeout = tapTimeout
            editor.holdTimeout = holdTimeout
        }
    }
}

extension DualRoleBehavior {
    /// The hold style as the editor shows it, which is one choice.
    private var shownStyle: (early: Bool, quickTap: Bool, keys: [String]) {
        if activateHoldOnOtherKey { return (true, false, []) }
        if quickTap { return (false, true, []) }
        return (false, false, customTapKeys)
    }

    /// An edited tap and hold with the saved settings the editor cannot show.
    /// Choosing another hold style replaces them, because they decide the style too.
    func keepingWhatIsNotShown(of saved: DualRoleBehavior) -> DualRoleBehavior {
        guard shownStyle == saved.shownStyle else { return self }
        var result = saved
        if tapAction.kanataOutput != saved.tapAction.kanataOutput { result.tapAction = tapAction }
        if holdAction.kanataOutput != saved.holdAction.kanataOutput { result.holdAction = holdAction }
        result.tapTimeout = tapTimeout
        result.holdTimeout = holdTimeout
        return result
    }
}
