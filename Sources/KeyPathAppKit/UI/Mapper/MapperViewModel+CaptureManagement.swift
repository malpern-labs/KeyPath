import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Capture Management

extension MapperViewModel {
    /// Record one key or shortcut. Hold, a combo's output and the first view all use this.
    /// A modifier counts once it is let go by itself. Escape cancels; the on-screen keyboard can still choose it.
    /// It listens until it has an answer or the recording ends, however long the person takes.
    func recordOneKey(onCancel: @escaping (MapperViewModel) -> Void, onKey: @escaping (MapperViewModel, String) -> Void) {
        endOneKeyRecording()
        let id = UUID()
        oneKeyRecording = id
        let capture = recorder()
        var presses = SingleKeyCapture()
        let take: @MainActor (MapperViewModel, KeyPress) -> Void = { mapper, press in
            let written = mapper.convertSequenceToKanataFormat(KeySequence(keys: [press], captureMode: .single))
            guard let key = KanataKeyConverter.knownKanataKey(written) else { return }
            mapper.endOneKeyRecording()
            onKey(mapper, key)
        }
        // A key delivered after the recording ended belongs to nothing.
        capture.onModifierReleased = { [weak self] keyCode in
            Task { @MainActor [weak self] in
                guard let self, oneKeyRecording == id, let press = presses.released(keyCode) else { return }
                take(self, press)
            }
        }
        capture.listensUntilStopped = true
        capture.startSequenceCapture(mode: .sequence) { [weak self] sequence in
            Task { @MainActor [weak self] in
                guard let self, oneKeyRecording == id, let key = sequence.keys.last else { return }
                switch presses.pressed(key) {
                case .wait: break
                case .cancel:
                    endOneKeyRecording()
                    onCancel(self)
                case let .take(press): take(self, press)
                }
            }
        }
    }

    func endOneKeyRecording() {
        guard oneKeyRecording != nil else { return }
        oneKeyRecording = nil
        keyboardCapture?.stopCapture()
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

        // Nothing was typed, so everything stays as it was.
        guard let sequence = multiTapPendingSequence else {
            multiTapCancelHandler?()
            multiTapStopHandler?()
            return
        }

        let action = convertSequenceToKanataFormat(sequence)
        multiTapFinalizeHandler?(action)
        multiTapStopHandler?()
    }

    private func stopMultiTapSequenceCapture(finalize: Bool) {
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
        endRecordings(replacing: [.output])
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
    /// so it ends, and is saved there, before any of them changes. Every recording ends by one rule:
    /// what was already typed is kept, and with nothing typed everything stays as it was.
    /// Name what is about to be replaced by another choice, and only that is dropped.
    func endRecordings(replacing: Set<Recorded> = []) {
        guard isRecordingAnything else { return }
        cancelChange()
        endKeyRecording(keepingOutput: !replacing.contains(.output))
        endAddedBehaviorRecording(keeping: !replacing.contains(.addedBehavior))
    }

    /// Throw away what was typed. Only Escape and Cancel do that.
    func cancelRecordings() {
        guard isRecordingAnything else { return }
        cancelChange()
        endKeyRecording(keepingInput: false, keepingOutput: false)
        endAddedBehaviorRecording(keeping: false)
    }

    enum Recorded { case output, addedBehavior }

    /// Hold, a combo's output and the multi-taps.
    private func endAddedBehaviorRecording(keeping: Bool) {
        endOneKeyRecording()
        stopMultiTapSequenceCapture(finalize: keeping)
        advancedBehavior.clearRecordingFlags()
    }

    /// The input, the output and the Shift output.
    private func endKeyRecording(keepingInput: Bool = true, keepingOutput: Bool) {
        guard isRecordingInput || isRecordingOutput || isRecordingShiftedOutput else { return }
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        keyboardCapture?.stopCapture()

        let wasRecordingInput = isRecordingInput
        let wasRecordingOutput = isRecordingOutput
        let wasRecordingShiftedOutput = isRecordingShiftedOutput
        isRecordingInput = false
        isRecordingOutput = false
        isRecordingShiftedOutput = false

        // Recording clears these first, so one present now was typed in this recording.
        let typedInput = keepingInput && inputSequence != nil
        let typedOutput = keepingOutput && (outputSequence != nil || selectedSystemAction != nil)
        let typedShiftedOutput = keepingOutput && shiftedOutputSequence != nil

        if wasRecordingInput, !typedInput, let savedInput {
            (inputLabel, inputSequence, inputKeyCode) = savedInput
        }
        if wasRecordingOutput, !typedOutput {
            if let savedOutput { output = savedOutput } else { outputLabel = "A" }
        }
        if wasRecordingShiftedOutput, !typedShiftedOutput {
            shiftedOutputLabel = savedShiftedOutputLabel
            shiftedOutputSequence = savedShiftedOutputSequence
        }
        savedOutput = nil
        savedShiftedOutputLabel = nil
        savedShiftedOutputSequence = nil

        statusMessage = nil
        if wasRecordingInput { showRecordedInput() }
        if (wasRecordingOutput && typedOutput) || (wasRecordingShiftedOutput && typedShiftedOutput) { autosaveCapturedMapping() }
    }

    /// The one capture every recording uses. If it cannot start, whatever was recording ends and says why.
    /// If the person goes to another app, it ends as it does when they choose another key.
    func recorder() -> KeyboardCapture {
        let capture = keyboardCapture ?? KeyboardCapture()
        keyboardCapture = capture
        // A capture that is still running ignores a new one, so the new recording would wait for ever.
        capture.stopCapture()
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
        isRecordingInput || isRecordingOutput || isRecordingShiftedOutput
            || advancedBehavior.isAnyRecording || change != nil
            || oneKeyRecording != nil || multiTapStopHandler != nil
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
