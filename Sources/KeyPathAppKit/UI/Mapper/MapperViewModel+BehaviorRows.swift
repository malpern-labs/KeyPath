import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Capturing, cancelling and removing added behaviors

extension MapperViewModel {
    func queueBehaviorSave(kanataManager: RuntimeCoordinator) -> Task<Void, Never> {
        let editor = editorIdentity
        let preceding = pendingCaptureSave
        let token = UUID()
        pendingSaveToken = token
        let task = Task {
            defer { if pendingSaveToken == token { pendingCaptureSave = nil } }
            await preceding?.value
            guard editorIdentity == editor, preceding == nil || !statusIsError else { return }
            await save(kanataManager: kanataManager, keepingStoredTap: true)
        }
        pendingCaptureSave = task
        return task
    }

    func beginBehaviorSelection(_ kind: MapperBehaviorRows.Kind, from current: MapperBehaviorRows.Kind, shifted: Bool) -> Bool {
        guard kind != current || shifted else { return false }
        // An idle picker can reselect a row just after it commits a URL.
        // Only an active recording needs to invalidate the capture.
        if isRecordingInput || isRecordingOutput || isRecordingShiftedOutput || advancedBehavior.isAnyRecording {
            stopRecording()
            stopAllRecording()
        }
        return true
    }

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
        // These replacements are actions. Shift variants require a keystroke.
        if selectedDeviceCondition == nil { rule.shiftedOutput = nil }
        guard let stored = storedRule(kanataManager: kanataManager), stored.id == rule.id else { return }
        guard stored.isEnabled || stored.id == presetRuleID else {
            rule.shiftedOutput = nil
            return
        }
        guard selectedDeviceCondition == nil else { return }
        if rule.id == presetRuleID, stored.id == rule.id { rule.isEnabled = stored.isEnabled }
        rule.behavior = stored.behavior?.replacingTap(with: KanataBehaviorRenderer.parseActionString(rule.action.kanataOutput))
    }

    /// What a single tap sends now. Editing another row passes the saved tap
    /// through untouched: the editor cannot show every kind of tap action.
    func tapOutput(keepingStoredTap: Bool, kanataManager: RuntimeCoordinator) -> String? {
        if keepingStoredTap, selectedAppCondition == nil, let stored = storedRule(kanataManager: kanataManager), stored.isEnabled || stored.id == presetRuleID,
           stored.deviceOverrides?.isEmpty != false
        {
            return (stored.behavior?.tapAction ?? stored.action).kanataOutput
        }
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
        guard selectedAppCondition == nil, selectedDeviceCondition == nil, !isRecordingInput else {
            refuse(Self.addedBehaviorScopeRefusal)
            return false
        }
        guard loadedRuleIsCurrent(kanataManager) else { return false }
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

        let editor = editorIdentity
        let outcome = await kanataManager.rulesManager.removeBehavior(behavior, input: stored.input, layer: targetLayer, ruleID: stored.id, allowDisabled: stored.id == presetRuleID, expected: stored)
        kanataManager.refreshRuleMappings()
        if let undo = outcome.undo {
            onRemapApplied?(stored.isEnabled && !hasSequenceInput ? keyCode : nil, targetLayer.kanataName, undo)
        }

        let sameKey = editorIdentity == editor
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
            if !kanataManager.rulesManager.customRules.contains(where: { $0.id == stored.id }) {
                forgetRemovedRule(stored.id)
                reloadAfterReset(kanataManager, code: keyCode)
            } else {
                loadedRule = storedRule(kanataManager: kanataManager)
            }
            lastSavedRuleID = nil
            showTransientStatus(String(localized: "✓ Removed"))
        }
        return true
    }

    /// Layer refresh may be hidden by an app override. Read the actual
    /// restored rule, including Tap, without disturbing another editor.
    func reloadAfterUndo(_ undo: RuleCollectionsManager.RemapUndo, manager: RuntimeCoordinator) {
        guard selectedAppCondition == nil, selectedDeviceCondition == nil,
              !isRecordingInput, !isRecordingOutput, !isRecordingShiftedOutput,
              !advancedBehavior.isAnyRecording, !isSaving, let input = currentInputKanataString() else { return }
        let layer = layerFromString(currentLayer)
        let before = undo.before.customRules
        let after = undo.after.customRules
        let changed = (before + after).contains { rule in
            rule.targetLayer == layer && rule.isForKey(input) &&
                (presetRuleID == nil || presetRuleID == rule.id) &&
                before.first(where: { $0.id == rule.id }) != after.first(where: { $0.id == rule.id })
        }
        guard changed else { return }
        lastSavedRuleID = nil
        if let rule = storedRule(kanataManager: manager) {
            setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: input, outputLabel: rule.action.outputString)
            presetRuleID = rule.id
            applyExistingBehavior(rule, for: input)
        } else {
            presetRuleID = nil
            reloadAfterReset(manager, code: inputKeyCode)
        }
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
    func storedRule(kanataManager: RuntimeCoordinator, includingDisabled: Bool = false) -> CustomRule? {
        let layer = layerFromString(currentLayer)
        guard let input = currentInputKanataString() else { return nil }
        if let presetRuleID {
            return kanataManager.rulesManager.customRules.first {
                $0.id == presetRuleID && $0.targetLayer == layer && $0.isForKey(input)
            }
        }
        guard let rule = kanataManager.getCustomRule(forInput: input, layer: layer), rule.isEnabled || includingDisabled else { return nil }
        return rule
    }

    func loadedRuleIsCurrent(_ manager: RuntimeCoordinator) -> Bool {
        if loadedVacancy, storedRule(kanataManager: manager) != nil {
            refuse(String(localized: "This rule changed. Select the key again before editing."))
            return false
        }
        guard let loadedRule else { return true }
        guard storedRule(kanataManager: manager)?.id == loadedRule.id,
              manager.rulesManager.matchesPersistedRule(loadedRule)
        else {
            refuse(String(localized: "This rule changed. Select the key again before editing."))
            return false
        }
        return true
    }

    func editingRule(_ manager: RuntimeCoordinator, input: String, output: String, layer: RuleCollectionLayer) -> CustomRule? {
        guard loadedRuleIsCurrent(manager) else {
            isSaving = false
            return nil
        }
        guard presetRuleID != nil else {
            return manager.makeCustomRule(input: input, output: output, layer: layer)
        }
        guard var rule = storedRule(kanataManager: manager), rule.isForKey(input), rule.targetLayer == layer else {
            isSaving = false
            statusMessage = String(localized: "Failed to save")
            statusIsError = true
            return nil
        }
        rule.action = output.hasPrefix("(") ? .rawKanata(output) : .keystroke(key: output)
        rule.behavior = nil
        return rule
    }

    var hasSequenceInput: Bool {
        guard let inputSequence else { return false }
        return inputSequence.keys.count > 1 || inputSequence.keys.first?.modifiers.isEmpty == false ||
            KanataKeyConverter.chordKeys(in: inputSequence.keys.first?.baseKey ?? "") != nil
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
