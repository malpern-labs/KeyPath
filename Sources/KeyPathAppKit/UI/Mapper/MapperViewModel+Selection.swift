import Foundation
import KeyPathCore
import KeyPathRulesCore

extension MapperViewModel {
    var canSave: Bool {
        inputSequence != nil && (outputSequence != nil || output.action != nil)
    }

    var hasShiftedOutputConfigured: Bool {
        shiftedOutputSequence != nil
    }

    /// Whether the current input key has a standard shift symbol (e.g., 1->!, ;->:)
    var defaultShiftSymbol: String? {
        LabelMetadata.forLabel(inputLabel).shiftSymbol
    }

    var shiftedOutputBlockingReason: String? {
        if selectedAppCondition != nil {
            return String(localized: "Shift output is only available for rules that apply everywhere.")
        }
        if output.action != nil {
            return String(localized: "Shift output works only with keystroke output.")
        }
        if advancedBehavior.hasAdvancedConfig {
            return String(localized: "Shift output isn't available with hold, combo, or multi-tap behaviors.")
        }
        return nil
    }

    var canUseShiftedOutput: Bool {
        shiftedOutputBlockingReason == nil
    }

    var isIdentityKeystrokeMapping: Bool {
        guard !advancedBehavior.hasAdvancedConfig,
              let inputKanata = currentInputKanataString(),
              let outputSequence
        else {
            return false
        }

        let outputKanata = convertSequenceToKanataFormat(outputSequence)
        return inputKanata.caseInsensitiveCompare(outputKanata) == .orderedSame
    }

    func configure(kanataManager: RuntimeCoordinator) {
        self.kanataManager = kanataManager
        Task {
            await refreshAvailableLayers()
        }
    }

    /// Set the current layer.
    func setLayer(_ layer: String) {
        // A capture belongs to the key and layer it started on.
        if layer != currentLayer, advancedBehavior.isAnyRecording { stopAllRecording() }
        if layer != currentLayer {
            cancelChange()
            dismissStatus()
            packAnswer = nil
        }
        currentLayer = layer
        AppLogger.shared.log("🗂️ [MapperViewModel] Layer set to: \(layer)")
    }

    /// Update input from a key click in the overlay (used by mapper drawer).
    /// An input that is not one key, such as a combination, has no key code.
    func setInputFromKeyClick(
        keyCode: UInt16?,
        inputLabel: String,
        outputLabel: String,
        appIdentifier: String? = nil,
        systemActionIdentifier: String? = nil,
        urlIdentifier: String? = nil,
        shiftedOutputKey: String? = nil
    ) {
        // The drawer refreshes the same key when a save lands, which must not
        // take away what the save just said.
        let isRefresh = keyCode != nil && keyCode == inputKeyCode && !isRecordingMacro && !isRecordingInput && !isRecordingOutput && !isRecordingShiftedOutput
        if !isRefresh { stopRecording() }
        if keyCode != inputKeyCode, advancedBehavior.isAnyRecording { stopAllRecording() }
        lastSavedRuleID = nil
        if !isRefresh { packAnswer = nil }

        inputKeyCode = keyCode
        self.inputLabel = formatKeyForDisplay(inputLabel)
        inputSequence = KeySequence(
            keys: [KeyPress(baseKey: inputLabel, modifiers: [], keyCode: Int64(keyCode ?? 0))],
            captureMode: .single
        )

        selectedAppCondition = nil
        selectedDeviceCondition = nil
        clearShiftedOutput()

        output = output(app: appIdentifier, url: urlIdentifier, systemAction: systemActionIdentifier, key: outputLabel)
        applyShiftedOutputPreset(shiftedOutputKey)

        if !hasShiftedOutputConfigured, let defaultShift = defaultShiftSymbol {
            shiftedOutputLabel = defaultShift
            shiftedOutputSequence = KeySequence(
                keys: [KeyPress(baseKey: defaultShift, modifiers: [], keyCode: 0)],
                captureMode: .single
            )
            isShiftedOutputDefault = true
        }

        Task { await updateAppsWithMapping() }

        // The same key refreshing (a save just landed) must not end a capture in progress.
        guard !advancedBehavior.isAnyRecording else { return }
        advancedBehavior.holdAction = ""
        advancedBehavior.doubleTapAction = ""
        advancedBehavior.tapDanceSteps = []
        advancedBehavior.macroBehavior = nil
        advancedBehavior.comboKeys = []
        advancedBehavior.comboOutput = ""
        advancedBehavior.holdBehavior = .basic
        advancedBehavior.tapTimeout = 200
        advancedBehavior.holdTimeout = 200
        advancedBehavior.customTapKeysText = ""
    }

    /// Load behavior from existing custom rule for the current input key.
    func loadBehaviorFromExistingRule(kanataManager: RuntimeCoordinator) {
        guard let inputKey = inputKeyCode.map({ OverlayKeyboardView.keyCodeToKanataName($0) }) ?? currentInputKanataString() else { return }
        dropStaleTryIt(kanataManager: kanataManager)

        guard let existingRule = kanataManager.getCustomRule(forInput: inputKey, layer: layerFromString(currentLayer)) else {
            if !hasShiftedOutputConfigured, let defaultShift = defaultShiftSymbol {
                shiftedOutputLabel = defaultShift
                shiftedOutputSequence = KeySequence(
                    keys: [KeyPress(baseKey: defaultShift, modifiers: [], keyCode: 0)],
                    captureMode: .single
                )
                isShiftedOutputDefault = true
            }
            // A pack's hold stays with the key while the drawer refreshes.
            if let behavior = packAnswer?.behavior, !advancedBehavior.isAnyRecording { load(behavior, for: inputKey) }
            AppLogger.shared.pressedKey("📖 [MapperViewModel] No existing behavior for input '\(inputKey)'")
            return
        }
        if existingRule.isEnabled, let chosen = output(for: existingRule.behavior?.tapAction ?? existingRule.action) { output = chosen }
        applyShiftedOutputPreset(existingRule.shiftedOutput)
        if hasShiftedOutputConfigured {
            isShiftedOutputDefault = false
        } else if let defaultShift = defaultShiftSymbol {
            shiftedOutputLabel = defaultShift
            shiftedOutputSequence = KeySequence(
                keys: [KeyPress(baseKey: defaultShift, modifiers: [], keyCode: 0)],
                captureMode: .single
            )
            isShiftedOutputDefault = true
        }

        guard !advancedBehavior.isAnyRecording else { return }
        guard let behavior = existingRule.behavior else {
            AppLogger.shared.pressedKey("📖 [MapperViewModel] No existing behavior for input '\(inputKey)'")
            return
        }
        load(behavior, for: inputKey)
    }

    /// The one way to change which app a rule is for. Shows what is saved for that app, or for every
    /// app, and keeps nothing that was on screen for the other.
    func limit(to app: AppConditionInfo?) {
        // What was being recorded is saved for the app it was recorded for.
        if isRecordingAnything {
            stopRecording()
            if advancedBehavior.isAnyRecording { stopAllRecording() }
        }
        show(savedFor: app)
        let key = currentInputKanataString()
        let shown = outputLabel
        appRuleLoad = Task {
            if isSaving {
                await autosave?.value
                guard isShowing(app, key: key, output: shown) else { return }
                show(savedFor: app)
            }
            guard let app, let key, layerFromString(currentLayer) == .base else { return }
            let shown = outputLabel
            let apps = await appKeymapStore.getAppsWithMapping(forInputKey: key)
            guard isShowing(app, key: key, output: shown),
                  let rule = apps.first(where: { $0.mapping.bundleIdentifier == app.bundleIdentifier })?.overrides.first(where: { $0.isForKey(key) })
            else { return }
            show(rule.action)
        }
    }

    /// Whether the editor is still where it was, with nothing recorded or chosen since.
    func isShowing(_ app: AppConditionInfo?, key: String?, output: String) -> Bool {
        selectedAppCondition?.bundleIdentifier == app?.bundleIdentifier && currentInputKanataString() == key
            && outputLabel == output && !isSaving && !isRecordingAnything
    }

    private func show(savedFor app: AppConditionInfo?) {
        showSavedForEveryApp()
        selectedAppCondition = app
        guard app != nil else { return }
        // An app's rule only replaces the key. Hold and Shift belong to the rule for every app.
        advancedBehavior.reset()
        clearShiftedOutput()
    }

    /// Show what this key does in every app, by the saved rules and packs.
    private func showSavedForEveryApp() {
        selectedDeviceCondition = nil
        guard let kanataManager, let key = inputKeyCode.map({ OverlayKeyboardView.keyCodeToKanataName($0) }) ?? currentInputKanataString() else { return }
        let rules = kanataManager.rulesManager
        let answer = SavedRules(collections: rules.ruleCollections, customRules: rules.customRules)
            .answer(for: key, layer: layerFromString(currentLayer))
        let input = (label: inputLabel, sequence: inputSequence)
        setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: key, outputLabel: key)
        // A combination stays as it was recorded.
        if inputKeyCode == nil { (inputLabel, inputSequence) = input }
        if let tap = answer?.parts.first(where: { $0.trigger == .tap })?.action { show(tap) }
        reloadStoredBehavior(kanataManager: kanataManager)
        if case .collection = answer?.source { showPack(answer) }
    }

    func show(_ action: KeyAction) {
        // Rules saved before 1.8 hold the action as text.
        let action = if case let .rawKanata(text) = action { KanataBehaviorRenderer.parseActionString(text) } else { action }
        output = output(for: action)
            ?? ChosenOutput(label: KeyDisplayFormatter.format(action.displayName), .keys(Self.sequence(of: action.outputString)))
    }

    /// Show a saved behavior in the editor.
    func load(_ behavior: MappingBehavior, for inputKey: String) {
        switch behavior {
        case let .dualRole(dualRole):
            advancedBehavior.holdAction = dualRole.holdActionString
            advancedBehavior.tapTimeout = dualRole.tapTimeout
            advancedBehavior.holdTimeout = dualRole.holdTimeout

            if dualRole.activateHoldOnOtherKey {
                advancedBehavior.holdBehavior = .triggerEarly
            } else if dualRole.quickTap {
                advancedBehavior.holdBehavior = .quickTap
            } else if !dualRole.customTapKeys.isEmpty {
                advancedBehavior.holdBehavior = .customKeys
                advancedBehavior.customTapKeysText = dualRole.customTapKeys.joined(separator: " ")
            } else {
                advancedBehavior.holdBehavior = .basic
            }

            AppLogger.shared.pressedKey("📖 [MapperViewModel] Loaded dualRole behavior for '\(inputKey)': hold='\(dualRole.holdAction)'")

        case let .tapOrTapDance(tapBehavior):
            switch tapBehavior {
            case .tap:
                AppLogger.shared.pressedKey("📖 [MapperViewModel] Loaded tap behavior for '\(inputKey)'")
            case let .tapDance(tapDance):
                advancedBehavior.tapTimeout = tapDance.windowMs
                if tapDance.steps.count > 1 {
                    advancedBehavior.doubleTapAction = tapDance.steps[1].actionString
                }
                if tapDance.steps.count > 2 {
                    advancedBehavior.tapDanceSteps = tapDance.steps.dropFirst(2).map { step in
                        (label: step.label, action: step.actionString, isRecording: false)
                    }
                }

                AppLogger.shared.pressedKey("📖 [MapperViewModel] Loaded tapDance behavior for '\(inputKey)': \(tapDance.steps.count) steps, windowMs=\(tapDance.windowMs)")
            }

        case let .macro(macro):
            advancedBehavior.macroBehavior = macro
            AppLogger.shared.pressedKey("📖 [MapperViewModel] Loaded macro behavior for '\(inputKey)'")

        case let .chord(chord):
            advancedBehavior.comboKeys = chord.keys.filter { !KanataKeyConverter.isSameKey($0, inputKey) }
            advancedBehavior.comboOutput = chord.outputString
            advancedBehavior.comboTimeout = chord.timeout

            AppLogger.shared.pressedKey("📖 [MapperViewModel] Loaded chord behavior for '\(inputKey)': keys=\(chord.keys), output='\(chord.outputString)'")
        }
    }

    /// Update the list of apps that have a mapping for the currently selected input key.
    func updateAppsWithMapping() async {
        guard let keyCode = inputKeyCode else {
            appsWithCurrentKeyMapping = []
            return
        }
        let inputKey = OverlayKeyboardView.keyCodeToKanataName(keyCode)
        appsWithCurrentKeyMapping = await appKeymapStore.getAppsWithMapping(forInputKey: inputKey)
    }

    /// Apply preset values from overlay click.
    func applyPresets(
        input: String,
        output: String,
        layer: String? = nil,
        inputKeyCode: UInt16? = nil,
        appIdentifier: String? = nil,
        systemActionIdentifier: String? = nil,
        urlIdentifier: String? = nil,
        shiftedOutput: String? = nil
    ) {
        stopRecording()

        originalInputKey = input
        originalOutputKey = output
        originalShiftedOutputKey = shiftedOutput
        originalAppIdentifier = appIdentifier
        originalSystemActionIdentifier = systemActionIdentifier
        originalURL = urlIdentifier
        originalLayer = layer

        lastSavedRuleID = nil
        clearShiftedOutput()

        if let layer {
            currentLayer = layer
        }

        inputLabel = formatKeyForDisplay(input)
        let keyCodeToUse = inputKeyCode ?? 0
        inputSequence = KeySequence(
            keys: [KeyPress(baseKey: input, modifiers: [], keyCode: Int64(keyCodeToUse))],
            captureMode: .single
        )

        self.output = self.output(app: appIdentifier, url: urlIdentifier, systemAction: systemActionIdentifier, key: output)
        applyShiftedOutputPreset(shiftedOutput)

        if let inputKeyCode {
            self.inputKeyCode = inputKeyCode
        }

        statusMessage = nil
        statusIsError = false

        AppLogger.shared.pressedKey("📝 [MapperViewModel] Applied presets: \(input) → \(output) [layer: \(currentLayer)] [inputKeyCode: \(keyCodeToUse)]")
    }

    /// Format a kanata key name for display (e.g., "leftmeta" -> "cmd").
    func formatKeyForDisplay(_ key: String) -> String {
        AppLogger.shared.pressedKey("🔤 [MapperViewModel] formatKeyForDisplay input: '\(key)'")
        let result = KeyDisplayFormatter.format(key)
        AppLogger.shared.pressedKey("🔤 [MapperViewModel] formatKeyForDisplay output: '\(result)'")
        return result
    }

    func formattedSequenceForDisplay(_ sequence: String) -> String {
        sequence
            .split(separator: " ")
            .map { formatKeyForDisplay(String($0)) }
            .joined(separator: " ")
    }

    func applyShiftedOutputPreset(_ shiftedOutput: String?) {
        guard let shiftedOutput = shiftedOutput?.trimmingCharacters(in: .whitespacesAndNewlines),
              !shiftedOutput.isEmpty
        else {
            clearShiftedOutput()
            return
        }

        originalShiftedOutputKey = shiftedOutput
        shiftedOutputLabel = formattedSequenceForDisplay(shiftedOutput)
        shiftedOutputSequence = KeySequence(
            keys: [KeyPress(baseKey: shiftedOutput, modifiers: [], keyCode: 0)],
            captureMode: .single
        )
        isShiftedOutputDefault = false
    }
}
