import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Capture Management

extension MapperViewModel {
    /// Simple single-key capture for hold/double-tap/tap-dance actions
    func startSimpleKeyCapture(onCapture: @escaping (String) -> Void) {
        stopSimpleKeyCapture()
        let token = UUID()
        simpleKeyCaptureToken = token
        var loneModifier = LoneModifierCapture()
        simpleKeyCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            if event.type == .flagsChanged {
                guard let name = loneModifier.flagsChanged(keyCode: event.keyCode, flags: event.modifierFlags) else { return event }
                onCapture(name)
                self?.stopSimpleKeyCapture()
                return event
            }

            // Escape cancels recording
            if event.keyCode == 53 {
                self?.stopAllRecording()
                return nil
            }

            // A key KeyPath has no name for is not captured: saving one breaks the configuration.
            guard let keyName = Self.keyName(keyCode: event.keyCode, modifiers: event.modifierFlags) else {
                NSSound.beep()
                return nil
            }
            onCapture(keyName)
            self?.stopSimpleKeyCapture()
            return nil
        }

        // Timeout after 10 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self else { return }
            guard simpleKeyCaptureToken == token else { return }
            let isAnyRecording = isRecordingHold || isRecordingDoubleTap || tapDanceSteps.contains { $0.isRecording }
            if isAnyRecording {
                stopAllRecording()
            }
        }
    }

    func startMultiTapSequenceCapture(
        onUpdate: @escaping (String) -> Void,
        onFinalize: @escaping (String) -> Void,
        onCancel: @escaping () -> Void = {},
        onStop: @escaping () -> Void
    ) {
        stopMultiTapSequenceCapture(finalize: false)
        captureGeneration += 1
        let generation = captureGeneration
        multiTapUpdateHandler = onUpdate
        multiTapFinalizeHandler = onFinalize
        multiTapCancelHandler = onCancel
        multiTapStopHandler = onStop
        multiTapPendingSequence = nil

        if keyboardCapture == nil {
            keyboardCapture = KeyboardCapture()
        }

        guard let capture = keyboardCapture else {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to create KeyboardCapture for multi-tap")
            stopMultiTapSequenceCapture(finalize: false)
            return
        }

        capture.startSequenceCapture(mode: .sequence) { [weak self] sequence in
            guard let self else { return }
            let viewModel = self

            Task { @MainActor [weak viewModel] in
                // A key delivered after the capture ended belongs to nothing.
                guard let viewModel, viewModel.captureGeneration == generation, viewModel.multiTapUpdateHandler != nil else { return }
                // Escape cancels, as it does for Hold. The output picker can still assign it.
                if let key = sequence.keys.last, key.keyCode == 53, key.modifiers.isEmpty {
                    viewModel.stopMultiTapSequenceCapture(finalize: false)
                    return
                }
                viewModel.multiTapPendingSequence = sequence
                let action = viewModel.convertSequenceToKanataFormat(sequence)
                viewModel.multiTapUpdateHandler?(action)
                viewModel.multiTapFinalizeTimer?.invalidate()
                viewModel.multiTapFinalizeTimer = Timer.scheduledTimer(
                    withTimeInterval: viewModel.sequenceFinalizeDelay,
                    repeats: false
                ) { [weak viewModel] timer in
                    let timerID = ObjectIdentifier(timer)
                    // This timer is scheduled on the main actor's run loop.
                    MainActor.assumeIsolated {
                        guard let viewModel, viewModel.multiTapFinalizeTimer.map(ObjectIdentifier.init) == timerID else { return }
                        viewModel.finalizeMultiTapSequence()
                    }
                }
            }
        }
    }

    func finalizeMultiTapSequence() {
        multiTapFinalizeTimer?.invalidate()
        multiTapFinalizeTimer = nil
        keyboardCapture?.stopCapture()

        defer {
            multiTapUpdateHandler = nil
            multiTapFinalizeHandler = nil
            multiTapCancelHandler = nil
            multiTapStopHandler = nil
            multiTapPendingSequence = nil
        }

        guard let sequence = multiTapPendingSequence else {
            multiTapStopHandler?()
            return
        }

        let action = convertSequenceToKanataFormat(sequence)
        multiTapFinalizeHandler?(action)
        multiTapStopHandler?()
    }

    func stopMultiTapSequenceCapture(finalize: Bool) {
        if finalize {
            finalizeMultiTapSequence()
            return
        }

        multiTapFinalizeTimer?.invalidate()
        multiTapFinalizeTimer = nil
        keyboardCapture?.stopCapture()
        multiTapCancelHandler?()
        multiTapStopHandler?()
        multiTapUpdateHandler = nil
        multiTapFinalizeHandler = nil
        multiTapCancelHandler = nil
        multiTapStopHandler = nil
        multiTapPendingSequence = nil
    }

    /// Stop all recording states
    func stopAllRecording() {
        stopSimpleKeyCapture()
        stopMultiTapSequenceCapture(finalize: false)
        advancedBehavior.stopAllRecording()
    }

    func stopSimpleKeyCapture() {
        if let monitor = simpleKeyCaptureMonitor {
            NSEvent.removeMonitor(monitor)
        }
        simpleKeyCaptureMonitor = nil
        simpleKeyCaptureToken = nil
    }

    /// Convert key event to kanata key name
    /// Nil for a key KeyPath has no Kanata name for.
    static func keyName(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> String? {
        var prefix = ""
        if modifiers.contains(.command) { prefix += "M-" }
        if modifiers.contains(.control) { prefix += "C-" }
        if modifiers.contains(.option) { prefix += "A-" }
        if modifiers.contains(.shift) { prefix += "S-" }

        let keyName: String? = switch keyCode {
        case 0: "a"
        case 1: "s"
        case 2: "d"
        case 3: "f"
        case 4: "h"
        case 5: "g"
        case 6: "z"
        case 7: "x"
        case 8: "c"
        case 9: "v"
        case 11: "b"
        case 12: "q"
        case 13: "w"
        case 14: "e"
        case 15: "r"
        case 16: "y"
        case 17: "t"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 22: "6"
        case 23: "5"
        case 24: "="
        case 25: "9"
        case 26: "7"
        case 27: "-"
        case 28: "8"
        case 29: "0"
        case 30: "]"
        case 31: "o"
        case 32: "u"
        case 33: "["
        case 34: "i"
        case 35: "p"
        case 36: "ret"
        case 37: "l"
        case 38: "j"
        case 39: "'"
        case 40: "k"
        case 41: ";"
        case 42: "\\"
        case 43: ","
        case 44: "/"
        case 45: "n"
        case 46: "m"
        case 47: "."
        case 48: "tab"
        case 49: "spc"
        case 50: "`"
        case 51: "bspc"
        case 53: "esc"
        case 55: "lmet"
        case 56: "lsft"
        case 57: "caps"
        case 58: "lalt"
        case 59: "lctl"
        case 60: "rsft"
        case 61: "ralt"
        case 62: "rctl"
        case 63: "fn"
        case 96: "f5"
        case 97: "f6"
        case 98: "f7"
        case 99: "f3"
        case 100: "f8"
        case 101: "f9"
        case 103: "f11"
        case 105: "f13"
        case 107: "f14"
        case 109: "f10"
        case 111: "f12"
        case 113: "f15"
        case 118: "f4"
        case 119: "end"
        case 120: "f2"
        case 121: "pgdn"
        case 122: "f1"
        case 123: "left"
        case 124: "right"
        case 125: "down"
        case 126: "up"
        default: Self.sharedKeyName(keyCode)
        }

        return keyName.map { prefix + $0 }
    }

    /// Keys this file's table leaves out (Home, Page Up, Forward Delete, F16 and up), by the shared table.
    private static func sharedKeyName(_ keyCode: UInt16) -> String? {
        let name = KanataKeyCodeMap.overlayName(for: keyCode)
        return name.hasPrefix("unknown-") ? nil : KanataKeyConverter.convertToKanataKey(name)
    }

    func startInputRecording() {
        rememberOutputDraft()
        let restoreOutput = restoreOutputDraft
        restoreOutputDraft = { [
            restoreOutput,
            selectedAppCondition,
            originalInputKey,
            originalOutputKey,
            originalAppIdentifier,
            originalSystemActionIdentifier,
            originalURL,
            originalLayer,
            currentLayer,
            lastSavedRuleID,
            appPresetOverride,
            appScopeInferred,
            advancedBehavior
        ] editor in
            editor.originalInputKey = originalInputKey
            editor.originalOutputKey = originalOutputKey
            editor.originalAppIdentifier = originalAppIdentifier
            editor.originalSystemActionIdentifier = originalSystemActionIdentifier
            editor.originalURL = originalURL
            editor.originalLayer = originalLayer
            editor.currentLayer = currentLayer
            editor.lastSavedRuleID = lastSavedRuleID
            editor.appPresetOverride = appPresetOverride
            editor.appScopeInferred = appScopeInferred
            editor.advancedBehavior = advancedBehavior
            editor.appConditionManager.selectedAppCondition = selectedAppCondition
            restoreOutput?(editor)
        }
        previousInput = (inputKeyCode, inputSequence, inputLabel, presetRuleID, appScopeInferred ? nil : selectedAppCondition)
        isRecordingInput = true
        inputSequence = nil
        inputKeyCode = nil
        inputLabel = "..."
        statusMessage = String(localized: "Press keys (sequence supported)")
        statusIsError = false
        startCapture(target: .input)
    }

    /// A captured media key can replace both Tap and Shift. Roll back the
    /// entire draft together if recording ends without a committed output.
    private func rememberOutputDraft() {
        restoreOutputDraft = { [
            outputLabel,
            outputSequence,
            selectedApp,
            selectedSystemAction,
            selectedURL,
            selectedURLFavicon,
            selectedFolder,
            selectedScript,
            selectedLayerOutput,
            shiftedOutputSequence,
            shiftedOutputLabel,
            originalShiftedOutputKey,
            isShiftedOutputDefault,
            macroBehavior,
            comboKeys,
            comboOutput
        ] editor in
            editor.outputLabel = outputLabel
            editor.outputSequence = outputSequence
            editor.selectedApp = selectedApp
            editor.selectedSystemAction = selectedSystemAction
            editor.selectedURL = selectedURL
            editor.selectedURLFavicon = selectedURLFavicon
            editor.selectedFolder = selectedFolder
            editor.selectedScript = selectedScript
            editor.selectedLayerOutput = selectedLayerOutput
            editor.shiftedOutputSequence = shiftedOutputSequence
            editor.shiftedOutputLabel = shiftedOutputLabel
            editor.originalShiftedOutputKey = originalShiftedOutputKey
            editor.isShiftedOutputDefault = isShiftedOutputDefault
            editor.macroBehavior = macroBehavior
            editor.comboKeys = comboKeys
            editor.comboOutput = comboOutput
        }
    }

    func startOutputRecording() {
        rememberOutputDraft()

        isRecordingOutput = true
        outputSequence = nil
        outputLabel = "..."
        // Clear system action/app so keycap shows recording state
        selectedSystemAction = nil
        selectedApp = nil
        statusMessage = String(localized: "Press keys (sequence supported)")
        statusIsError = false
        startCapture(target: .output)
    }

    func startShiftedOutputRecording() {
        guard canUseShiftedOutput else {
            statusMessage = shiftedOutputBlockingReason
            statusIsError = true
            return
        }

        rememberOutputDraft()

        isRecordingShiftedOutput = true
        shiftedOutputLabel = "..."
        shiftedOutputSequence = nil
        statusMessage = String(localized: "Press keys for Shift output")
        statusIsError = false
        startCapture(target: .shiftedOutput)
    }

    func startCapture(target: CaptureTarget) {
        captureGeneration += 1
        let generation = captureGeneration
        // Create keyboard capture if needed
        if keyboardCapture == nil {
            keyboardCapture = KeyboardCapture()
        }

        guard let capture = keyboardCapture else {
            AppLogger.shared.error("❌ [MapperViewModel] Failed to create KeyboardCapture")
            stopRecording()
            return
        }

        // Use sequence mode for multi-key support
        capture.startSequenceCapture(mode: .sequence) { [weak self] sequence in
            guard let self else { return }
            let viewModel = self

            Task { @MainActor [weak viewModel] in
                guard let viewModel, viewModel.captureGeneration == generation else { return }
                // Update the captured sequence (streaming updates)
                if target == .input {
                    viewModel.inputSequence = sequence
                    viewModel.inputLabel = sequence.displayString
                    // Store first key's keyCode for overlay-style rendering
                    // Guard against negative keyCodes (e.g., -1 for modifier-only keys or unknown keys)
                    if let firstKey = sequence.keys.first,
                       firstKey.keyCode >= 0,
                       firstKey.keyCode <= Int64(UInt16.max)
                    {
                        let keyCode = UInt16(firstKey.keyCode)
                        viewModel.inputKeyCode = keyCode

                        // Look up current mapping for this key and update output
                        viewModel.lookupAndSetOutput(forKeyCode: keyCode)
                    }
                } else if target == .shiftedOutput {
                    viewModel.isShiftedOutputDefault = false
                    viewModel.shiftedOutputSequence = sequence
                    viewModel.shiftedOutputLabel = sequence.displayString
                } else {
                    viewModel.applyCapturedOutput(sequence)
                }

                // Reset finalize timer - wait for more keys
                viewModel.finalizeTimer?.invalidate()
                viewModel.finalizeTimer = Timer.scheduledTimer(
                    withTimeInterval: viewModel.sequenceFinalizeDelay,
                    repeats: false
                ) { [weak viewModel] timer in
                    let timerID = ObjectIdentifier(timer)
                    // This timer is scheduled on the main actor's run loop.
                    MainActor.assumeIsolated {
                        guard let viewModel, viewModel.finalizeTimer.map(ObjectIdentifier.init) == timerID else { return }
                        viewModel.finalizeCapture()
                    }
                }
            }
        }
    }

    /// Look up the current output for a key code from the overlay's layer map
    func applyRecordedAppScope(_ info: LayerKeyInfo) {
        guard let bundle = info.overrideBundleID, selectedDeviceCondition == nil else { return }
        if let explicit = selectedAppCondition {
            if explicit.bundleIdentifier == bundle { appPresetOverride = info.appOverride }
            return
        }
        appPresetOverride = info.appOverride
        // Inferred scope belongs to this one key, never the next capture update.
        appScopeInferred = true
        appConditionManager.selectedAppCondition = AppConditionInfo(
            bundleIdentifier: bundle,
            displayName: info.overrideAppName ?? bundle,
            icon: NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        )
    }

    func lookupAndSetOutput(forKeyCode keyCode: UInt16) {
        updateRecordedOutput(keyCode, mapping: LiveKeyboardOverlayController.shared.lookupCurrentMapping(forKeyCode: keyCode))
    }

    func updateRecordedOutput(_ keyCode: UInt16, mapping: (layer: String, info: LayerKeyInfo)?) {
        lastSavedRuleID = nil
        selectedLayerOutput = nil
        selectedFolder = nil
        selectedScript = nil
        advancedBehavior = AdvancedBehaviorManager()
        // Clear any selected app/system action since we're switching keys
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        clearShiftedOutput()

        let inputKey = OverlayKeyboardView.keyCodeToKanataName(keyCode)

        // Each streaming update is a fresh lookup. Only an explicit scope
        // from before capture belongs to the entire sequence.
        appPresetOverride = nil
        appScopeInferred = false
        if let previousInput { appConditionManager.selectedAppCondition = previousInput.app }
        if hasSequenceInput {
            let fullInput = currentInputKanataString() ?? inputKey
            let existing = kanataManager.flatMap { storedRule(kanataManager: $0) }
            let output = selectedAppCondition == nil && existing?.isEnabled == true ? existing?.action.outputString : nil
            outputLabel = formattedSequenceForDisplay(output ?? fullInput)
            outputSequence = output.map { KeySequence(keys: [KeyPress(baseKey: $0, modifiers: [], keyCode: 0)], captureMode: .single) }
            originalInputKey = fullInput
            originalOutputKey = output
            originalShiftedOutputKey = nil
            return
        }
        if let mapping, mapping.info.overrideBundleID == nil ||
            (selectedDeviceCondition == nil && (selectedAppCondition == nil || selectedAppCondition?.bundleIdentifier == mapping.info.overrideBundleID))
        {
            let info = mapping.info
            applyRecordedAppScope(info)

            if let appIdentifier = info.appLaunchIdentifier,
               let appInfo = appLaunchInfo(for: appIdentifier)
            {
                selectedApp = appInfo
                outputLabel = appInfo.name
                outputSequence = nil
                originalAppIdentifier = appIdentifier
                originalSystemActionIdentifier = nil
                originalURL = nil
                originalShiftedOutputKey = nil
                AppLogger.shared.log("🔍 [MapperViewModel] Key \(keyCode) is app launch: \(appInfo.name)")
            } else if let url = info.urlIdentifier {
                selectedURL = url
                outputLabel = extractDomain(from: url)
                outputSequence = nil
                originalURL = url
                originalAppIdentifier = nil
                originalSystemActionIdentifier = nil
                originalShiftedOutputKey = nil
                AppLogger.shared.log("🔍 [MapperViewModel] Key \(keyCode) is URL: \(url)")
            } else if let systemId = info.systemActionIdentifier,
                      let systemAction = SystemActionInfo.find(byOutput: systemId) ?? SystemActionInfo.find(byOutput: info.displayLabel)
            {
                selectedSystemAction = systemAction
                outputLabel = systemAction.name
                outputSequence = nil
                originalSystemActionIdentifier = systemId
                originalAppIdentifier = nil
                originalURL = nil
                originalShiftedOutputKey = nil
                AppLogger.shared.log("🔍 [MapperViewModel] Key \(keyCode) is system action: \(systemAction.name)")
            } else if let outputKey = info.outputKey {
                outputLabel = formatKeyForDisplay(outputKey)
                outputSequence = KeySequence(
                    keys: [KeyPress(baseKey: outputKey, modifiers: [], keyCode: 0)],
                    captureMode: .single
                )
                originalAppIdentifier = nil
                originalSystemActionIdentifier = nil
                originalURL = nil
                originalShiftedOutputKey = nil
            } else {
                // Fallback: use displayLabel as the output key
                outputLabel = info.displayLabel
                let outputKey = info.displayLabel.lowercased()
                outputSequence = KeySequence(
                    keys: [KeyPress(baseKey: outputKey, modifiers: [], keyCode: 0)],
                    captureMode: .single
                )
                originalAppIdentifier = nil
                originalSystemActionIdentifier = nil
                originalURL = nil
                originalShiftedOutputKey = nil
            }

            // Store original context for reset
            originalInputKey = inputKey
            originalOutputKey = info.outputKey ?? info.displayLabel
            originalLayer = mapping.layer
            currentLayer = mapping.layer

            AppLogger.shared.log("🔍 [MapperViewModel] Key \(keyCode) maps to: \(outputLabel) in layer \(currentLayer)")
        } else {
            // No mapping found - default to key maps to itself
            outputLabel = formatKeyForDisplay(inputKey)
            outputSequence = KeySequence(
                keys: [KeyPress(baseKey: inputKey, modifiers: [], keyCode: 0)],
                captureMode: .single
            )
            originalInputKey = inputKey
            originalOutputKey = inputKey
            originalShiftedOutputKey = nil
        }
    }

    /// A captured output. A lone media key (volume, brightness, play/pause…)
    /// is the system action it names, so the tile shows that action's symbol
    /// from the first moment and the save goes the system-action way; any
    /// other capture is a key sequence.
    func applyCapturedOutput(_ sequence: KeySequence) {
        // Keep the old action when cancelled. Only a real capture replaces it.
        guard !sequence.isEmpty else { return }
        // A macro or chord owns the whole output. Hold and multi-tap still
        // have an independent tap, so keep those when editing the tap.
        macroBehavior = nil
        advancedBehavior.comboKeys = []
        advancedBehavior.comboOutput = ""
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        if sequence.keys.count == 1, let press = sequence.keys.first, press.keyCode >= 1000,
           let action = SystemActionInfo.find(byOutput: KeyMappingFormatter.toKanataFormat(sequence)),
           action.isSupportedInDriverlessSession
        {
            selectSystemAction(action, autosave: false)
            return
        }
        selectedSystemAction = nil
        selectedApp = nil
        outputSequence = sequence
        outputLabel = sequence.displayString
    }

    /// Choose a common output without entering keyboard recording.
    func selectOutputKeystroke(_ key: String, shifted: Bool = false) {
        stopRecording(replacingOutput: true)
        if shifted {
            guard canUseShiftedOutput else {
                statusMessage = shiftedOutputBlockingReason
                statusIsError = true
                return
            }
            let sequence = KeySequence(keys: [KeyPress(baseKey: key, modifiers: [], keyCode: 0)], captureMode: .single)
            shiftedOutputSequence = sequence
            shiftedOutputLabel = sequence.displayString
            isShiftedOutputDefault = false
            autosaveCapturedMapping(shifted: true)
            return
        }
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        selectedFolder = nil
        selectedScript = nil
        selectedLayerOutput = nil
        applyCapturedOutput(KeySequence(
            keys: [KeyPress(baseKey: key, modifiers: [], keyCode: 0)],
            captureMode: .single
        ))
        autosaveCapturedMapping()
    }

    private func finishInputSelection() {
        if let kanataManager { reloadStoredBehavior(kanataManager: kanataManager) }
        let editor = editorIdentity
        /// The foreground overlay cannot supply a different app's revision.
        /// Use the picker snapshot, or finish loading it for a newly chosen key.
        func applyExplicitOverride() {
            guard editor == editorIdentity, !appScopeInferred, appPresetOverride == nil,
                  !isSaving, pendingCaptureSave == nil, !advancedBehavior.isAnyRecording,
                  let scope = selectedAppCondition, let input = currentInputKanataString(),
                  let map = appsWithCurrentKeyMapping.first(where: { $0.mapping.bundleIdentifier == scope.bundleIdentifier }),
                  map.overrides.contains(where: { KanataKeyConverter.isSameKey($0.inputKey, input) })
            else { return }
            selectAppScope(scope)
        }
        applyExplicitOverride()
        Task {
            await updateAppsWithMapping()
            applyExplicitOverride()
        }
    }

    func finalizeCapture() {
        restoreOutputDraft = nil
        captureGeneration += 1
        finalizeTimer?.invalidate()
        finalizeTimer = nil

        let selectingInput = isRecordingInput
        let editingShift = isRecordingShiftedOutput
        previousInput = nil
        // Stop recording but keep the captured sequence
        keyboardCapture?.stopCapture()
        isRecordingInput = false
        isRecordingOutput = false
        isRecordingShiftedOutput = false
        statusMessage = nil

        // Choosing an input only selects the key. It is not an output edit.
        if selectingInput {
            finishInputSelection()
            return
        }
        AppLogger.shared.log("🎯 [MapperViewModel] finalizeCapture: canSave=\(canSave) selectedApp=\(selectedApp?.name ?? "nil") inputSeq=\(inputSequence?.displayString ?? "nil")")

        autosaveCapturedMapping(shifted: editingShift)
    }

    /// Auto-save when input is captured and we have either output or app/system action/URL/folder/script.
    /// Every way this can decline to save says so: the overlay has no Save button,
    /// so a silent return here looks to the user like a mapping that vanished.
    func autosaveCapturedMapping(shifted: Bool = false) {
        guard canSave else {
            AppLogger.shared.log("🎯 [MapperViewModel] Autosave skipped: nothing saveable yet (canSave=false)")
            return
        }
        guard let manager = kanataManager else {
            AppLogger.shared.errorUnlessQuietTest("❌ [MapperViewModel] Autosave skipped: no runtime coordinator configured")
            statusMessage = String(localized: "Couldn't save: the Mapper isn't connected to the runtime. Reopen the overlay.")
            statusIsError = true
            return
        }
        let editor = editorIdentity
        let preceding = pendingCaptureSave
        let token = UUID()
        pendingSaveToken = token
        pendingCaptureSave = Task {
            defer { if pendingSaveToken == token { pendingCaptureSave = nil } }
            await preceding?.value
            guard editor == editorIdentity else { return }
            statusIsError = false
            if shifted {
                await save(kanataManager: manager, keepingStoredTap: true, editingShift: true)
                return
            }
            if selectedURL != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveURLMapping")
                await saveURLMapping(kanataManager: manager)
            } else if selectedApp != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveAppLaunchMapping")
                await saveAppLaunchMapping(kanataManager: manager)
            } else if selectedSystemAction != nil {
                clearShiftedOutput()
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveSystemActionMapping")
                await saveSystemActionMapping(kanataManager: manager)
            } else if selectedFolder != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveFolderMapping")
                await saveFolderMapping(kanataManager: manager)
            } else if selectedScript != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveScriptMapping")
                await saveScriptMapping(kanataManager: manager)
            } else {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling save (keystroke mapping)")
                await save(kanataManager: manager)
            }
        }
    }

    func stopRecording(replacingOutput: Bool = false) {
        pendingRecordingStart?.cancel()
        pendingRecordingStart = nil
        // Entering Hold or multi-tap can stop an already-ended tap twice.
        // The second stop must not invalidate its queued save.
        if replacingOutput || isRecordingInput || isRecordingOutput || isRecordingShiftedOutput || isRecordingMacro {
            captureGeneration += 1
        }
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        keyboardCapture?.stopCapture()

        let pickedInput = isRecordingInput && inputSequence != nil
        let wasRecordingOutput = isRecordingOutput
        let wasRecordingShiftedOutput = isRecordingShiftedOutput
        let wasRecordingMacro = isRecordingMacro
        // Recording clears the sequence first, so one present now was captured
        // in this session; ending early (before the 0.8s finalize) must keep it.
        let capturedOutput = (wasRecordingOutput && (outputSequence != nil || selectedSystemAction != nil))
            || (wasRecordingShiftedOutput && shiftedOutputSequence != nil)
        isRecordingInput = false
        isRecordingOutput = false
        isRecordingShiftedOutput = false
        isRecordingMacro = false

        if inputSequence == nil, let previousInput {
            restoreOutputDraft?(self)
            inputLabel = previousInput.label
            inputSequence = previousInput.sequence
            inputKeyCode = previousInput.code
            presetRuleID = previousInput.preset
        } else if inputSequence == nil, !replacingOutput {
            inputLabel = "A"
            inputKeyCode = 0 // Default to A key
        }

        previousInput = nil
        if pickedInput, !replacingOutput { finishInputSelection() }

        if wasRecordingOutput || wasRecordingShiftedOutput, !capturedOutput {
            restoreOutputDraft?(self)
        }
        restoreOutputDraft = nil

        if wasRecordingMacro {
            if macroBehavior == nil || macroBehavior?.effectiveOutputs.isEmpty == true {
                macroBehavior = savedMacroBehavior
            }
            savedMacroBehavior = nil
        }

        statusMessage = nil
        if capturedOutput, !replacingOutput { autosaveCapturedMapping(shifted: wasRecordingShiftedOutput) }
    }

    func discardRecording() {
        // The drawer stays mounted behind the gate. Keep it from consuming
        // further keystrokes or saving the last partial recording.
        if isRecordingInput { inputSequence = nil }
        if isRecordingOutput {
            outputSequence = nil
            selectedSystemAction = nil
        }
        if isRecordingShiftedOutput { shiftedOutputSequence = nil }
        stopRecording(replacingOutput: true)
        stopAllRecording()
        keyboardCapture = nil
        showingURLDialog = false
        scriptAwaitingPermission = nil
    }

    func acceptsDrawerPreset(_ info: [AnyHashable: Any]) -> Bool {
        guard let id = info["ruleID"] as? UUID else { return true }
        guard let original = info["ruleSnapshot"] as? CustomRule, original.id == id,
              kanataManager?.rulesManager.matchesPersistedRule(original) == true
        else {
            statusMessage = String(localized: "This rule changed. Select the key again before editing.")
            statusIsError = true
            return false
        }
        return true
    }

    func stopKeyCapture() {
        stopRecording()
        stopAllRecording()
        keyboardCapture = nil
    }
}
