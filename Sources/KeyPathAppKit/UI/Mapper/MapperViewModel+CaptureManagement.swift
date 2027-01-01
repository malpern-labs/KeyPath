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

        recorder().startSequenceCapture(mode: .sequence) { [weak self] sequence in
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
        savedInput = (inputLabel, inputSequence, inputKeyCode)
        isRecordingInput = true
        inputSequence = nil
        inputKeyCode = nil
        inputLabel = "..."
        statusMessage = String(localized: "Press keys (sequence supported)")
        statusIsError = false
        startCapture(target: .input)
    }

    func startOutputRecording() {
        // Put back if nothing is captured. What is captured replaces all of it.
        savedOutput = output
        output = ChosenOutput(label: "...")

        isRecordingOutput = true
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

        savedShiftedOutputLabel = shiftedOutputLabel
        savedShiftedOutputSequence = shiftedOutputSequence

        isRecordingShiftedOutput = true
        shiftedOutputLabel = "..."
        shiftedOutputSequence = nil
        statusMessage = String(localized: "Press keys for Shift output")
        statusIsError = false
        startCapture(target: .shiftedOutput)
    }

    private func isRecording(_ target: CaptureTarget) -> Bool {
        switch target {
        case .input: isRecordingInput
        case .output: isRecordingOutput
        case .shiftedOutput: isRecordingShiftedOutput
        }
    }

    func startCapture(target: CaptureTarget) {
        // Use sequence mode for multi-key support
        recorder().startSequenceCapture(mode: .sequence) { [weak self] sequence in
            guard let self else { return }
            let viewModel = self

            Task { @MainActor [weak viewModel] in
                // A key delivered after the capture ended belongs to nothing.
                guard let viewModel, viewModel.isRecording(target) else { return }
                // Update the captured sequence (streaming updates)
                if target == .input {
                    viewModel.inputSequence = sequence
                    viewModel.inputLabel = sequence.displayString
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
        let wasRecordingInput = isRecordingInput
        isRecordingInput = false
        isRecordingOutput = false
        isRecordingShiftedOutput = false
        statusMessage = nil
        if wasRecordingInput { return showRecordedInput() }

        AppLogger.shared.log("🎯 [MapperViewModel] finalizeCapture: canSave=\(canSave) selectedApp=\(selectedApp?.name ?? "nil") hasInput=\(inputSequence != nil)")
        AppLogger.shared.pressedKey("🎯 [MapperViewModel] finalizeCapture: inputSeq=\(inputSequence?.displayString ?? "nil")")

        autosaveCapturedMapping()
    }

    /// Save what the editor shows now. The only way a view saves it: the editor is read at once,
    /// before the key, app, keyboard or layer can change.
    @discardableResult
    func saveNow(keepingStoredTap: Bool = false) -> Task<Void, Never>? {
        guard let kanataManager else { return nil }
        let save = Task.immediate { await self.save(kanataManager: kanataManager, keepingStoredTap: keepingStoredTap) }
        autosave = save
        return save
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
        // Reads the editor now: the key, app or layer may change before a plain Task would start.
        autosave = Task.immediate {
            if output.action != nil {
                await saveChosenAction(kanataManager: manager)
            } else {
                AppLogger.shared.log("🎯 [MapperViewModel] Calling save (keystroke mapping)")
                await save(kanataManager: manager)
            }
        }
    }

    /// Naming a key changes nothing, so show what it does now, for the same app or keyboard.
    private func showRecordedInput() {
        savedInput = nil
        // A combination or a sequence is not one key, so it has no key code.
        if let keys = inputSequence?.keys, inputKeyCode == nil, keys.count == 1, keys[0].modifiers.isEmpty {
            inputKeyCode = UInt16(exactly: keys[0].keyCode)
        }
        limit(to: selectedAppCondition, keepingKeyboard: true)
    }

    /// What is being recorded belongs to the key, app, keyboard and layer it was begun on,
    /// so it ends, and is saved there, before any of them changes.
    func endRecordings() {
        guard isRecordingAnything else { return }
        stopRecording()
        if advancedBehavior.isAnyRecording { stopAllRecording() }
    }

    func stopRecording(replacingOutput: Bool = false) {
        cancelChange()
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        keyboardCapture?.stopCapture()

        let wasRecordingInput = isRecordingInput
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

        if wasRecordingInput, inputSequence == nil, let savedInput {
            (inputLabel, inputSequence, inputKeyCode) = savedInput
        }

        // For output: restore saved state if nothing was captured during this recording session
        if wasRecordingOutput, !capturedOutput {
            // Restore previous output state
            if let savedOutput {
                output = savedOutput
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
        savedOutput = nil
        savedShiftedOutputLabel = nil
        savedShiftedOutputSequence = nil

        if wasRecordingMacro {
            if macroBehavior == nil || macroBehavior?.effectiveOutputs.isEmpty == true {
                macroBehavior = savedMacroBehavior
            }
            savedMacroBehavior = nil
        }

        statusMessage = nil
        if wasRecordingInput { showRecordedInput() }
        if capturedOutput, !replacingOutput { autosaveCapturedMapping() }
    }

    /// The one capture every recording uses. If it cannot start, whatever was recording ends and says why.
    /// If the person goes to another app, it ends as it does when they choose another key.
    func recorder() -> KeyboardCapture {
        let capture = keyboardCapture ?? KeyboardCapture()
        keyboardCapture = capture
        capture.onFailure = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.stopKeyCapture()
                self?.refuse(reason)
            }
        }
        capture.onLeave = { [weak self] in self?.stopKeyCapture() }
        return capture
    }

    var isRecordingAnything: Bool {
        isRecordingInput || isRecordingOutput || isRecordingShiftedOutput || isRecordingMacro
            || advancedBehavior.isAnyRecording || change != nil
    }

    /// End recording and wait until what was recorded is saved, and any recording begun meanwhile.
    /// What the save said stays on screen: ending a recording clears it, so that is done only when there is one.
    /// False when another key was chosen while waiting.
    func finishRecordings() async -> Bool {
        // A key being recorded is known only once its recording ends.
        endRecordings()
        let keyCode = inputKeyCode
        await savesToFinish()
        while isRecordingAnything, inputKeyCode == keyCode {
            endRecordings()
            await savesToFinish()
        }
        return inputKeyCode == keyCode
    }

    func stopKeyCapture() {
        endRecordings()
        keyboardCapture = nil
    }
}
