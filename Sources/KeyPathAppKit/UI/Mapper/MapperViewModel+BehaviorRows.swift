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
        loadBehaviorFromExistingRule(kanataManager: kanataManager)
    }

    static var laterTapRefusal: String {
        String(localized: "Remove the higher tap count first.")
    }

    private func refuse(_ message: String) {
        statusMessage = message
        statusIsError = true
    }

    /// The rule the editor loaded for this key, by either name the key can be saved under.
    private func storedRule(kanataManager: RuntimeCoordinator) -> CustomRule? {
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
