import Foundation
import KeyPathCore
import KeyPathRulesCore

/// One change to one key, from choosing what to change until it is saved or cancelled.
/// It carries everything the save needs, so nothing left over from an earlier change,
/// another key or the editor behind More choices can end up in the rule.
struct KeyChange: Identifiable {
    enum Ask: Equatable {
        case key, shortcut, hold, app
    }

    let id = UUID()
    let ask: Ask
    let key: String
    let keyCode: UInt16?
    let keyLabel: String
    let layer: RuleCollectionLayer
    /// What the key did when the change began.
    let before: KeyAnswer?

    /// Whether the next key pressed is the answer.
    var listens: Bool {
        ask != .app
    }

    /// The rule to save. Everything but the part that was asked for stays as it was.
    /// Nil when the key cannot do both.
    func rule(doing action: KeyAction, replacing stored: CustomRule?) -> CustomRule? {
        let tap = before?.parts.first { $0.trigger == .tap }?.action ?? .keystroke(key: key)
        var rule = CustomRule(input: key, action: ask == .hold ? tap : action, targetLayer: layer)
        if let stored {
            // The same key twice would not be a valid configuration, so it keeps its identity,
            // but a rule that is off gives nothing else to the new one.
            rule = CustomRule(id: stored.id, title: stored.title, input: stored.input, action: rule.action,
                              createdAt: stored.createdAt, targetLayer: layer)
            if case .rule = before?.source, case .keystroke = rule.action { rule.shiftedOutput = stored.shiftedOutput }
        }
        rule.notes = "Created via Mapper [\(layer.kanataName) layer]"
        guard ask == .hold else {
            rule.behavior = before?.behavior?.replacingTap(with: action)
            return rule
        }
        switch before?.behavior {
        case var .dualRole(dualRole):
            dualRole.holdAction = action
            rule.behavior = .dualRole(dualRole)
        case nil, .tapOrTapDance(.tap):
            guard rule.shiftedOutput == nil else { return nil }
            rule.behavior = .dualRole(DualRoleBehavior(tapAction: tap, holdAction: action))
        case .tapOrTapDance, .macro, .chord:
            return nil
        }
        return rule
    }
}

extension MapperViewModel {
    /// Begin a change to the selected key. Any other change or capture ends.
    func startChange(_ ask: KeyChange.Ask, of answer: KeyAnswer?, key: String, layer: RuleCollectionLayer) {
        guard !isSaving, answer?.dependsOnKeyboard != true, answer?.canChange(ask == .hold ? .hold : .tap) != false else { return }
        stopRecording()
        stopAllRecording()
        dismissStatus()
        let change = KeyChange(ask: ask, key: key, keyCode: inputKeyCode, keyLabel: inputLabel, layer: layer, before: answer)
        self.change = change
        if change.listens { listen(for: change) }
    }

    func cancelChange() {
        guard let change else { return }
        self.change = nil
        if change.listens { keyboardCapture?.stopCapture() }
    }

    /// Take the first key or shortcut. Escape cancels; the on-screen keyboard can still answer.
    private func listen(for change: KeyChange) {
        let capture = keyboardCapture ?? KeyboardCapture()
        keyboardCapture = capture
        var presses = SingleKeyCapture()
        // A key delivered after the change ended belongs to nothing.
        let take: @MainActor (MapperViewModel, KeyPress) -> Void = { mapper, press in
            let keys = mapper.convertSequenceToKanataFormat(KeySequence(keys: [press], captureMode: .single))
            Task { await mapper.finish(change, doing: KanataBehaviorRenderer.parseActionString(keys)) }
        }
        capture.onModifierReleased = { [weak self] keyCode in
            Task { @MainActor [weak self] in
                guard let self, self.change?.id == change.id, let press = presses.released(keyCode) else { return }
                take(self, press)
            }
        }
        capture.listensUntilStopped = true
        capture.startSequenceCapture(mode: .sequence) { [weak self] sequence in
            Task { @MainActor [weak self] in
                guard let self, self.change?.id == change.id, let key = sequence.keys.last else { return }
                // Recording could not start, and the "key" is the reason.
                guard key.keyCode >= 0 else {
                    cancelChange()
                    return refuse(key.baseKey)
                }
                switch presses.pressed(key) {
                case .wait: break
                case .cancel: cancelChange()
                case let .take(press): take(self, press)
                }
            }
        }
    }

    /// Save the answer. The change is over as soon as it has one.
    func finish(_ change: KeyChange, doing action: KeyAction) async {
        if self.change?.id == change.id { cancelChange() }
        guard !isSaving else { return }
        guard let kanataManager else {
            return refuse(String(localized: "Couldn't save: the Mapper isn't connected to the runtime. Reopen the overlay."))
        }
        let rules = kanataManager.rulesManager
        guard SavedRules(collections: rules.ruleCollections, customRules: rules.customRules)
            .answer(for: change.key, layer: change.layer) == change.before
        else {
            return refuse(String(localized: "This key changed while you were looking. Check it and try again."))
        }
        let stored = kanataManager.getCustomRule(forInput: change.key, layer: change.layer)
        guard let rule = change.rule(doing: action, replacing: stored) else {
            return refuse(String(localized: "A key can have a Hold action or multi-tap actions, not both. Clear one to save."))
        }
        if rule.behavior == nil, rule.shiftedOutput == nil, case let .keystroke(key) = rule.action,
           KanataKeyConverter.isSameKey(key, change.key),
           let refusal = Self.identityRefusal(input: change.key, layer: change.layer, hasRule: stored?.isEnabled == true, rules: rules)
        {
            return refuse(refusal)
        }
        let review = kanataManager.reviewAdmission(forProposed: rule)
        if let refusal = review.refusal { return refuse(refusal) }

        isSaving = true
        defer { isSaving = false }
        statusMessage = nil
        undoLastRemap = nil
        let packsBefore = rules.ruleCollections.filter(\.isEnabled)
        let result = await rules.saveRemap(rule)
        kanataManager.refreshRuleMappings()
        guard result.saved else {
            AppLogger.shared.error("❌ [KeyChange] The rule could not be saved")
            return refuse(String(localized: "Rule save failed — config could not be applied"))
        }
        SoundManager.shared.playGlassSound()
        if let undo = result.undo, let keyCode = change.keyCode { onRemapApplied?(keyCode, change.layer.kanataName, undo) }

        // Another key may have been selected while this one was saving.
        let isStillSelected = inputKeyCode == change.keyCode && layerFromString(currentLayer) == change.layer
        // Practice is for a hold the key did not have.
        let isNewHold = change.ask == .hold && change.before?.parts.contains { $0.trigger == .hold } != true
        let tryIt = change.keyCode.flatMap { keyCode in
            isStillSelected && isNewHold ? MapperTryIt(rule: rule, behavior: .hold, keyCode: keyCode, keyLabel: change.keyLabel) : nil
        }
        let packsOn = Set(rules.ruleCollections.filter(\.isEnabled).map(\.id))
        let turnedOff = packsBefore.filter { !packsOn.contains($0.id) }.map(\.name)
        if !turnedOff.isEmpty {
            showSaved(Self.savedMessage(turningOff: turnedOff), offering: tryIt, needsAnswer: true)
        } else {
            let message = review.notes.first.map { String(localized: "✓ Saved. \($0)") } ?? String(localized: "✓ Saved")
            showSaved(message, offering: tryIt, duration: .seconds(8), offersUndo: true)
        }
    }
}
