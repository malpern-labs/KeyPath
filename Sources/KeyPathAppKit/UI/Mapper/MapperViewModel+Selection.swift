import Foundation
import KeyPathCore
import KeyPathRulesCore

extension MapperViewModel {
    var canSave: Bool {
        inputSequence != nil && (outputSequence != nil || selectedApp != nil || selectedSystemAction != nil || selectedURL != nil)
    }

    var hasShiftedOutputConfigured: Bool {
        shiftedOutputSequence != nil
    }

    /// Whether the current input key has a standard shift symbol (e.g., 1->!, ;->:)
    var defaultShiftSymbol: String? {
        LabelMetadata.forLabel(inputLabel).shiftSymbol
    }

    var shiftedOutputBlockingReason: String? {
        if selectedAppCondition != nil || selectedDeviceCondition != nil {
            return String(localized: "Shift output is only available for rules that apply everywhere.")
        }
        let tap = kanataManager.flatMap { storedRule(kanataManager: $0) }?.action
        if selectedApp != nil || selectedSystemAction != nil || selectedURL != nil ||
            selectedFolder != nil || selectedScript != nil || selectedLayerOutput != nil ||
            tap?.isKeystroke == false || outputSequence?.keys.first?.baseKey.hasPrefix("(") == true
        {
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
        guard selectedApp == nil,
              selectedSystemAction == nil,
              selectedURL == nil,
              !advancedBehavior.hasAdvancedConfig,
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

    func selectDrawerLayer(_ name: String, display: ((String) -> Void)?) {
        setLayer(name)
        display?(name)
    }

    /// Set the current layer.
    var assignmentKeyCode: UInt16? {
        guard layerAssignmentInput != nil, selectedAppCondition == nil, selectedDeviceCondition == nil,
              loadedRule?.isEnabled != false else { return nil }
        return inputKeyCode
    }

    var layerAssignmentInput: String? {
        guard !hasSequenceInput, !isRecordingInput, let code = inputKeyCode,
              let input = currentInputKanataString(),
              KanataKeyConverter.isSameKey(input, OverlayKeyboardView.keyCodeToKanataName(code)) else { return nil }
        return OverlayKeyboardView.keyCodeToKanataName(code)
    }

    struct EditorIdentity: Equatable {
        let generation: Int
        let preset: UUID?
        let input: String?
        let code: UInt16?
        let layer: String
        let app: String?
        let device: DeviceConditionInfo?
    }

    var editorIdentity: EditorIdentity {
        EditorIdentity(generation: captureGeneration, preset: presetRuleID, input: currentInputKanataString(),
                       code: inputKeyCode, layer: currentLayer, app: selectedAppCondition?.bundleIdentifier,
                       device: selectedDeviceCondition)
    }

    var canInheritPhysicalHold: Bool {
        layerAssignmentInput != nil && selectedAppCondition == nil && selectedDeviceCondition == nil && presetRuleID == nil
    }

    func matchesLayerInput(_ input: String) -> Bool {
        layerAssignmentInput.map { KanataKeyConverter.isSameKey($0, input) } ?? false
    }

    func prepareHeldLayer(manager: RuntimeCoordinator, target: RuleCollectionLayer, info: LayerKeyInfo?) -> RuleCollectionsManager.HoldLayerRemap? {
        guard loadedRuleIsCurrent(manager), let input = layerAssignmentInput, selectedAppCondition == nil, selectedDeviceCondition == nil else { return nil }
        return manager.rulesManager.prepareHoldLayerRemap(input: input, source: layerFromString(currentLayer), target: target, fallbackTap: layerFallbackTap(info, input: input), ruleID: presetRuleID)
    }

    func layerFallbackTap(_ info: LayerKeyInfo?, input: String) -> KeyAction {
        // The effective map can contain a foreground app's override. The
        // layer transaction resolves saved global rules and packs itself.
        guard info?.overrideBundleID == nil else { return .keystroke(key: input) }
        return info?.actionLegends.first { $0.trigger == .tap }?.action ??
            KanataBehaviorRenderer.parseActionString(info?.outputKey ?? input)
    }

    var layerRefreshInput: String? {
        currentInputKanataString() ?? inputKeyCode.map { OverlayKeyboardView.keyCodeToKanataName($0) }
    }

    var acceptsLayerRefresh: Bool {
        (selectedAppCondition == nil || appScopeInferred) && selectedDeviceCondition == nil &&
            pendingRecordingStart == nil && !isSaving && !advancedBehavior.isAnyRecording &&
            !isRecordingInput && !isRecordingOutput && !isRecordingShiftedOutput && !hasSequenceInput
    }

    func keepsPresetDuringRefresh(_ rule: CustomRule, overrideBundleID: String? = nil) -> Bool {
        (!rule.isEnabled || overrideBundleID != nil) && presetRuleID == rule.id
    }

    func selectEverywhere() {
        guard selectedAppCondition != nil || selectedDeviceCondition != nil else { return }
        stopRecording(replacingOutput: true)
        selectedAppCondition = nil
        selectedDeviceCondition = nil
        guard let kanataManager, let input = currentInputKanataString() else { return }
        let rule = storedRule(kanataManager: kanataManager)
        let output = rule.flatMap { $0.isEnabled || $0.id == presetRuleID ? $0.action.outputString : nil }
        setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: input, outputLabel: output ?? input)
        reloadStoredBehavior(kanataManager: kanataManager)
    }

    func removeShiftVariant() {
        guard canClearGlobalMapping else { return }
        stopRecording(replacingOutput: true)
        clearShiftedOutput()

        if layerFromString(currentLayer) == .base, isIdentityKeystrokeMapping {
            revertToKeystroke()
        } else {
            autosaveCapturedMapping(shifted: true)
        }
    }

    func finishedTurningOff(_ id: UUID, manager: RuntimeCoordinator) {
        guard let input = currentInputKanataString(), selectedAppCondition == nil, selectedDeviceCondition == nil,
              presetRuleID == nil || presetRuleID == id,
              let rule = manager.rulesManager.customRules.first(where: {
                  $0.id == id && $0.targetLayer == layerFromString(currentLayer) && $0.isForKey(input)
              }) else { return }
        guard !rule.isEnabled else {
            statusMessage = String(localized: "Failed to save")
            statusIsError = true
            return
        }
        forgetRemovedRule(id)
        advancedBehavior.reset()
        let active = storedRule(kanataManager: manager)
        setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: input, outputLabel: active?.action.outputString ?? input)
        applyExistingBehavior(active, for: input)
    }

    func startPickedKeystroke() {
        if !isRecordingOutput { toggleOutputRecording() }
    }

    func setLayer(_ layer: String) {
        // A capture belongs to the key and layer it started on.
        if layer != currentLayer, advancedBehavior.isAnyRecording { stopAllRecording() }
        if layer != currentLayer {
            stopRecording(replacingOutput: true)
            presetRuleID = nil
            loadedRule = nil
            dismissStatus()
        }
        currentLayer = layer
        AppLogger.shared.log("🗂️ [MapperViewModel] Layer set to: \(layer)")
    }

    /// Update input from a key click in the overlay (used by mapper drawer).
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
        let sameInput = keyCode == inputKeyCode && currentInputKanataString().map { KanataKeyConverter.isSameKey($0, inputLabel) } == true
        let isRefresh = sameInput && !isRecordingMacro && !isRecordingInput && !isRecordingOutput && !isRecordingShiftedOutput
        // Replacing the editor state also invalidates any queued save for
        // an older capture, even if the user selected the same key again.
        captureGeneration += 1
        if !isRefresh { stopRecording(replacingOutput: true) }
        if !sameInput { presetRuleID = nil }
        if !sameInput, advancedBehavior.isAnyRecording { stopAllRecording() }
        lastSavedRuleID = nil

        inputKeyCode = keyCode
        loadedRule = nil
        self.inputLabel = formatKeyForDisplay(inputLabel)
        let presses = (KanataKeyConverter.chordKeys(in: inputLabel) ?? [inputLabel]).map { token in
            var key = String(token)
            var flags: ModifierSet = []
            let prefixes: [String: ModifierSet] = ["C-": .control, "A-": .option, "S-": .shift, "M-": .command]
            while key.count > 2, let flag = prefixes[String(key.prefix(2)).uppercased()] {
                flags.insert(flag)
                key.removeFirst(2)
            }
            let code = KanataKeyCodeMap.keyCode(for: key) ?? keyCode
            return KeyPress(baseKey: key, modifiers: flags, keyCode: Int64(code ?? 0))
        }
        let sequence = KeySequence(keys: presses, captureMode: presses.count > 1 ? .sequence : .single)
        inputSequence = sequence
        // A saved modifier chord has an ordered spelling. Rebuilding it from
        // flags can change that order, causing a second rule to be created.
        if keyCode == nil || presses.count > 1 || presses.first?.modifiers.isEmpty == false {
            originalSequenceInput = (sequence.id, inputLabel)
        }

        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        selectedAppCondition = nil
        selectedDeviceCondition = nil
        clearShiftedOutput()

        if let appId = appIdentifier, let appInfo = appLaunchInfo(for: appId) {
            selectedApp = appInfo
            self.outputLabel = appInfo.name
            outputSequence = nil
            AppLogger.shared.log("🖱️ [MapperViewModel] Key click - app launch: \(inputLabel) -> \(appInfo.name)")
        } else if let urlId = urlIdentifier {
            selectedURL = urlId
            self.outputLabel = extractDomain(from: urlId)
            outputSequence = nil
            AppLogger.shared.log("🖱️ [MapperViewModel] Key click - URL: \(inputLabel) -> \(urlId)")
        } else if let systemId = systemActionIdentifier, let systemAction = SystemActionInfo.find(byOutput: systemId) {
            selectedSystemAction = systemAction
            self.outputLabel = systemAction.name
            outputSequence = nil
            AppLogger.shared.log("🖱️ [MapperViewModel] Key click - system action: \(inputLabel) -> \(systemAction.name)")
        } else if let systemAction = SystemActionInfo.find(byOutput: outputLabel) {
            selectedSystemAction = systemAction
            self.outputLabel = systemAction.name
            outputSequence = nil
            AppLogger.shared.log("🖱️ [MapperViewModel] Key click - system action (fallback): \(inputLabel) -> \(systemAction.name)")
        } else {
            self.outputLabel = formatKeyForDisplay(outputLabel)
            outputSequence = KeySequence(
                keys: [KeyPress(baseKey: outputLabel, modifiers: [], keyCode: 0)],
                captureMode: .single
            )
            AppLogger.shared.log("🖱️ [MapperViewModel] Key click - key mapping: \(inputLabel) -> \(outputLabel)")
        }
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
        if selectedAppCondition != nil {
            if advancedBehavior.isAnyRecording { stopAllRecording() }
            clearShiftedOutput()
            advancedBehavior.reset()
            return
        }
        dropStaleTryIt(kanataManager: kanataManager)
        guard let inputKey = layerRefreshInput else { return }

        // A context-menu reset can remove the preset without changing the
        // selected physical key. Only a refresh may release that identity.
        if let id = presetRuleID, storedRule(kanataManager: kanataManager) == nil {
            forgetRemovedRule(id)
        }
        let rule = storedRule(kanataManager: kanataManager, includingDisabled: true)
        applyExistingBehavior(rule, for: inputKey)
    }

    func applyExistingBehavior(_ rule: CustomRule?, for inputKey: String) {
        loadedRule = rule.flatMap { $0.isEnabled || $0.id == presetRuleID ? $0 : nil }
        loadedVacancy = loadedRule == nil && presetRuleID == nil
        guard let existingRule = rule, existingRule.isEnabled || existingRule.id == presetRuleID else {
            // A click can carry a custom Shift preset from a rule that is now off.
            if rule?.isEnabled == false { clearShiftedOutput() }
            if !hasShiftedOutputConfigured, let defaultShift = defaultShiftSymbol {
                shiftedOutputLabel = defaultShift
                shiftedOutputSequence = KeySequence(
                    keys: [KeyPress(baseKey: defaultShift, modifiers: [], keyCode: 0)],
                    captureMode: .single
                )
                isShiftedOutputDefault = true
            }
            AppLogger.shared.log("📖 [MapperViewModel] No existing behavior for input '\(inputKey)'")
            return
        }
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
            AppLogger.shared.log("📖 [MapperViewModel] No existing behavior for input '\(inputKey)'")
            return
        }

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

            AppLogger.shared.log("📖 [MapperViewModel] Loaded dualRole behavior for '\(inputKey)': hold='\(dualRole.holdAction)'")

        case let .tapOrTapDance(tapBehavior):
            switch tapBehavior {
            case .tap:
                AppLogger.shared.log("📖 [MapperViewModel] Loaded tap behavior for '\(inputKey)'")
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

                AppLogger.shared.log("📖 [MapperViewModel] Loaded tapDance behavior for '\(inputKey)': \(tapDance.steps.count) steps, windowMs=\(tapDance.windowMs)")
            }

        case let .macro(macro):
            advancedBehavior.macroBehavior = macro
            AppLogger.shared.log("📖 [MapperViewModel] Loaded macro behavior for '\(inputKey)'")

        case let .chord(chord):
            advancedBehavior.comboKeys = chord.keys.filter { $0.lowercased() != inputKey.lowercased() }
            advancedBehavior.comboOutput = chord.outputString
            advancedBehavior.comboTimeout = chord.timeout

            AppLogger.shared.log("📖 [MapperViewModel] Loaded chord behavior for '\(inputKey)': keys=\(chord.keys), output='\(chord.outputString)'")
        }
    }

    /// Update the list of apps that have a mapping for the currently selected input key.
    func updateAppsWithMapping() async {
        guard let inputKey = layerRefreshInput else {
            appsWithCurrentKeyMapping = []
            return
        }
        let apps = await AppKeymapStore.shared.getAppsWithMapping(forInputKey: inputKey)
        if inputKey == layerRefreshInput { appsWithCurrentKeyMapping = apps }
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
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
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

        if let appIdentifier, let appInfo = appLaunchInfo(for: appIdentifier) {
            selectedApp = appInfo
            outputLabel = appInfo.name
            outputSequence = nil
            AppLogger.shared.log("🗺️ [MapperViewModel] Preset output is app launch: \(appInfo.name)")
        } else if let urlIdentifier {
            selectedURL = urlIdentifier
            outputLabel = extractDomain(from: urlIdentifier)
            outputSequence = nil
            AppLogger.shared.log("🗺️ [MapperViewModel] Preset output is URL: \(urlIdentifier)")
        } else if let systemActionIdentifier,
                  let systemAction = SystemActionInfo.find(byOutput: systemActionIdentifier)
        {
            selectedSystemAction = systemAction
            outputLabel = systemAction.name
            outputSequence = nil
            AppLogger.shared.log("🗺️ [MapperViewModel] Preset output is system action: \(systemAction.name)")
        } else if let systemAction = SystemActionInfo.find(byOutput: output) {
            selectedSystemAction = systemAction
            outputLabel = systemAction.name
            outputSequence = nil
            AppLogger.shared.log("🗺️ [MapperViewModel] Preset output is system action: \(systemAction.name)")
        } else {
            outputLabel = formatKeyForDisplay(output)
            outputSequence = KeySequence(
                keys: [KeyPress(baseKey: output, modifiers: [], keyCode: 0)],
                captureMode: .single
            )
        }
        applyShiftedOutputPreset(shiftedOutput)

        if let inputKeyCode {
            self.inputKeyCode = inputKeyCode
        }

        statusMessage = nil
        statusIsError = false

        AppLogger.shared.log("📝 [MapperViewModel] Applied presets: \(input) → \(output) [layer: \(currentLayer)] [inputKeyCode: \(keyCodeToUse)]")
    }

    /// Format a kanata key name for display (e.g., "leftmeta" -> "cmd").
    func formatKeyForDisplay(_ key: String) -> String {
        AppLogger.shared.log("🔤 [MapperViewModel] formatKeyForDisplay input: '\(key)'")
        let result = KeyDisplayFormatter.format(key)
        AppLogger.shared.log("🔤 [MapperViewModel] formatKeyForDisplay output: '\(result)'")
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
