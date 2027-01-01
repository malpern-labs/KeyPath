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
                guard let viewModel, viewModel.multiTapUpdateHandler != nil else { return }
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
        isRecordingInput = true
        inputSequence = nil
        inputKeyCode = nil
        inputLabel = "..."
        statusMessage = String(localized: "Press keys (sequence supported)")
        statusIsError = false
        startCapture(target: .input)
    }

    /// With `single`, the first key or shortcut is saved at once instead of waiting for more.
    func startOutputRecording(single: Bool = false) {
        // Save current output state before recording (for restore on cancel)
        savedOutputLabel = outputLabel
        savedOutputSequence = outputSequence
        savedSelectedApp = selectedApp
        savedSelectedSystemAction = selectedSystemAction

        isRecordingOutput = true
        outputSequence = nil
        outputLabel = "..."
        // Clear system action/app so keycap shows recording state
        selectedSystemAction = nil
        selectedApp = nil
        statusMessage = single ? nil : String(localized: "Press keys (sequence supported)")
        statusIsError = false
        if single { startSingleCapture() } else { startCapture(target: .output) }
    }

    func startShiftedOutputRecording() {
        guard canUseShiftedOutput else {
            statusMessage = shiftedOutputBlockingReason
            statusIsError = true
            return
        }

        savedShiftedOutputLabel = shiftedOutputLabel
        savedShiftedOutputSequence = shiftedOutputSequence

        isRecordingShiftedOutput = true
        shiftedOutputLabel = "..."
        shiftedOutputSequence = nil
        statusMessage = String(localized: "Press keys for Shift output")
        statusIsError = false
        startCapture(target: .shiftedOutput)
    }

    /// Take the first key or shortcut and save it. Escape cancels; the on-screen keyboard can still choose it.
    private func startSingleCapture() {
        let capture = keyboardCapture ?? KeyboardCapture()
        keyboardCapture = capture
        singleKeyCapture = SingleKeyCapture()
        // A key delivered after the capture ended belongs to nothing.
        let take: @MainActor (MapperViewModel, KeyPress) -> Void = { viewModel, key in
            viewModel.applyCapturedOutput(KeySequence(keys: [key], captureMode: .single))
            viewModel.finalizeCapture()
        }
        capture.onModifierReleased = { [weak self] keyCode in
            Task { @MainActor [weak self] in
                guard let self, isRecordingOutput, let key = singleKeyCapture.released(keyCode) else { return }
                take(self, key)
            }
        }
        capture.startSequenceCapture(mode: .sequence) { [weak self] sequence in
            Task { @MainActor [weak self] in
                guard let self, isRecordingOutput, let key = sequence.keys.last else { return }
                switch singleKeyCapture.pressed(key) {
                case .wait: break
                case .cancel: stopRecording()
                case let .take(key): take(self, key)
                }
            }
        }
    }

    private func isRecording(_ target: CaptureTarget) -> Bool {
        switch target {
        case .input: isRecordingInput
        case .output: isRecordingOutput
        case .shiftedOutput: isRecordingShiftedOutput
        }
    }

    func startCapture(target: CaptureTarget) {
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
                // A key delivered after the capture ended belongs to nothing.
                guard let viewModel, viewModel.isRecording(target) else { return }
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
    func lookupAndSetOutput(forKeyCode keyCode: UInt16) {
        // Clear any selected app/system action since we're switching keys
        selectedApp = nil
        selectedSystemAction = nil
        selectedURL = nil
        clearShiftedOutput()

        let inputKey = OverlayKeyboardView.keyCodeToKanataName(keyCode)

        // Look up the current mapping from the overlay controller
        if let mapping = LiveKeyboardOverlayController.shared.lookupCurrentMapping(forKeyCode: keyCode) {
            let info = mapping.info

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
                AppLogger.shared.pressedKey("🔍 [MapperViewModel] Key \(keyCode) is app launch: \(appInfo.name)")
            } else if let url = info.urlIdentifier {
                selectedURL = url
                outputLabel = extractDomain(from: url)
                outputSequence = nil
                originalURL = url
                originalAppIdentifier = nil
                originalSystemActionIdentifier = nil
                originalShiftedOutputKey = nil
                AppLogger.shared.pressedKey("🔍 [MapperViewModel] Key \(keyCode) is URL: \(url)")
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
                AppLogger.shared.pressedKey("🔍 [MapperViewModel] Key \(keyCode) is system action: \(systemAction.name)")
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

            AppLogger.shared.pressedKey("🔍 [MapperViewModel] Key \(keyCode) maps to: \(outputLabel) in layer \(currentLayer)")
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
        if sequence.keys.count == 1, let press = sequence.keys.first, press.keyCode >= 1000,
           let action = SystemActionInfo.find(byOutput: KeyMappingFormatter.toKanataFormat(sequence)),
           action.isSupportedInDriverlessSession
        {
            // Whoever captured it saves it.
            showSystemAction(action)
            return
        }
        outputSequence = sequence
        outputLabel = sequence.displayString
    }

    /// Choose a common output without entering keyboard recording.
    func selectOutputKeystroke(_ key: String) {
        stopRecording(replacingOutput: true)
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

    func finalizeCapture() {
        finalizeTimer?.invalidate()
        finalizeTimer = nil

        // Stop recording but keep the captured sequence
        keyboardCapture?.stopCapture()
        isRecordingInput = false
        isRecordingOutput = false
        isRecordingShiftedOutput = false
        statusMessage = nil

        AppLogger.shared.log("🎯 [MapperViewModel] finalizeCapture: canSave=\(canSave) selectedApp=\(selectedApp?.name ?? "nil") hasInput=\(inputSequence != nil)")
        AppLogger.shared.pressedKey("🎯 [MapperViewModel] finalizeCapture: inputSeq=\(inputSequence?.displayString ?? "nil")")

        autosaveCapturedMapping()
    }

    /// Auto-save when input is captured and we have either output or app/system action/URL/folder/script.
    /// Every way this can decline to save says so: the overlay has no Save button,
    /// so a silent return here looks to the user like a mapping that vanished.
    private func autosaveCapturedMapping() {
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
        Task {
            if selectedURL != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveURLMapping")
                await saveURLMapping(kanataManager: manager)
            } else if selectedApp != nil {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling saveAppLaunchMapping")
                await saveAppLaunchMapping(kanataManager: manager)
            } else if selectedSystemAction != nil {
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
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        keyboardCapture?.stopCapture()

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

        // Picking an output should leave an unset input alone.
        if inputSequence == nil, !replacingOutput {
            inputLabel = "A"
            inputKeyCode = 0 // Default to A key
        }

        // For output: restore saved state if nothing was captured during this recording session
        if wasRecordingOutput, !capturedOutput {
            // Restore previous output state
            if let savedLabel = savedOutputLabel {
                outputLabel = savedLabel
                outputSequence = savedOutputSequence
                selectedApp = savedSelectedApp
                selectedSystemAction = savedSelectedSystemAction
            } else {
                // No saved state, default to "A"
                outputLabel = "A"
            }
        }

        if wasRecordingShiftedOutput, shiftedOutputSequence == nil {
            shiftedOutputLabel = savedShiftedOutputLabel
            shiftedOutputSequence = savedShiftedOutputSequence
        }

        // Clear saved state
        savedOutputLabel = nil
        savedOutputSequence = nil
        savedShiftedOutputLabel = nil
        savedShiftedOutputSequence = nil
        savedSelectedApp = nil
        savedSelectedSystemAction = nil

        if wasRecordingMacro {
            if macroBehavior == nil || macroBehavior?.effectiveOutputs.isEmpty == true {
                macroBehavior = savedMacroBehavior
            }
            savedMacroBehavior = nil
        }

        statusMessage = nil
        if capturedOutput, !replacingOutput { autosaveCapturedMapping() }
    }

    func stopKeyCapture() {
        stopRecording()
        if advancedBehavior.isAnyRecording { stopAllRecording() }
        keyboardCapture = nil
    }
}
