import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

// MARK: - Capture Management

/// What the Mapper is recording. One value, so two recordings cannot run at once, and only this
/// file can change it, so nothing can forget one that is still listening.
@Observable
@MainActor
final class MapperRecording {
    enum Kind: Equatable {
        case input, output, shiftedOutput, hold, comboOutput
        case multiTap(Int)
    }

    fileprivate(set) var kind: Kind?
}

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

    /// Every recording begins here. Whatever was being recorded ends first, and is kept.
    func begin(_ kind: MapperRecording.Kind) {
        // What was said before is about something else. A refusal from ending the last one stays.
        statusMessage = nil
        endRecordings()
        recording.kind = kind
    }

    /// Ask for keys, unless ending the last recording just said why it was not saved.
    private func ask(_ prompt: String) {
        guard statusMessage == nil else { return }
        statusMessage = prompt
        statusIsError = false
    }

    /// Take away what `ask` said. A refusal stays.
    private func clearPrompt() {
        if !statusIsError { statusMessage = nil }
    }

    /// Whether this was still being recorded. An answer that comes after the recording ended is not one.
    func finish(_ kind: MapperRecording.Kind) -> Bool {
        guard recording.kind == kind else { return false }
        recording.kind = nil
        endOneKeyRecording()
        return true
    }

    func startMultiTapCapture(for count: Int) {
        begin(.multiTap(count))
        multiTapBefore = (multiTapAction(for: count) ?? "", macroBehavior)
        macroBehavior = nil
        recorder().startSequenceCapture(mode: .sequence) { [weak self] sequence in
            Task { @MainActor [weak self] in
                // A key delivered after the capture ended belongs to nothing.
                guard let self, recording.kind == .multiTap(count) else { return }
                // Escape cancels, as it does for Hold. The output picker can still assign it.
                if let key = sequence.keys.last, key.keyCode == 53, key.modifiers.isEmpty { return cancelRecordings() }
                multiTapPendingSequence = sequence
                setMultiTapAction(convertSequenceToKanataFormat(sequence), for: count)
                endAfterAPause()
            }
        }
    }

    /// The recording is over once no key has come for a moment.
    private func endAfterAPause() {
        finalizeTimer?.invalidate()
        finalizeTimer = Timer.scheduledTimer(withTimeInterval: sequenceFinalizeDelay, repeats: false) { [weak self] timer in
            let timerID = ObjectIdentifier(timer)
            // This timer is scheduled on the main actor's run loop.
            MainActor.assumeIsolated {
                guard let self, self.finalizeTimer.map(ObjectIdentifier.init) == timerID else { return }
                self.endRecordings()
            }
        }
    }

    func startInputRecording() {
        begin(.input)
        savedInput = (inputLabel, inputSequence, inputKeyCode)
        inputSequence = nil
        inputKeyCode = nil
        inputLabel = "..."
        ask(String(localized: "Press keys (sequence supported)"))
        startCapture(target: .input)
    }

    func startOutputRecording() {
        begin(.output)
        // Put back if nothing is captured. What is captured replaces all of it.
        savedOutput = output
        output = ChosenOutput(label: "...")

        ask(String(localized: "Press keys (sequence supported)"))
        startCapture(target: .output)
    }

    func startShiftedOutputRecording() {
        guard canUseShiftedOutput else {
            endRecordings()
            if let reason = shiftedOutputBlockingReason { refuse(reason) }
            return
        }

        begin(.shiftedOutput)
        savedShiftedOutputLabel = shiftedOutputLabel
        savedShiftedOutputSequence = shiftedOutputSequence

        shiftedOutputLabel = "..."
        shiftedOutputSequence = nil
        ask(String(localized: "Press keys for Shift output"))
        startCapture(target: .shiftedOutput)
    }

    func startCapture(target: MapperRecording.Kind) {
        // Use sequence mode for multi-key support
        recorder().startSequenceCapture(mode: .sequence) { [weak self] sequence in
            guard let self else { return }
            let viewModel = self

            Task { @MainActor [weak viewModel] in
                // A key delivered after the capture ended belongs to nothing.
                guard let viewModel, viewModel.recording.kind == target else { return }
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

                viewModel.endAfterAPause()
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
    /// Returns why what was typed could not be saved, if it could not. Whoever goes on to show
    /// another key or layer says it again there.
    @discardableResult
    func endRecordings(replacing: Set<Recorded> = []) -> String? {
        cancelChange()
        endOneKeyRecording()
        guard let kind = recording.kind else { return nil }
        let before = statusIsError ? statusMessage : nil
        end(kind, keeping: !replacing.contains(Recorded(kind)))
        return statusIsError && statusMessage != before ? statusMessage : nil
    }

    /// Throw away what was typed. Only Escape and Cancel do that.
    func cancelRecordings() {
        cancelChange()
        endOneKeyRecording()
        guard let kind = recording.kind else { return }
        end(kind, keeping: false)
    }

    enum Recorded {
        case input, output, addedBehavior

        init(_ kind: MapperRecording.Kind) {
            switch kind {
            case .input: self = .input
            case .output, .shiftedOutput: self = .output
            case .hold, .comboOutput, .multiTap: self = .addedBehavior
            }
        }
    }

    private func end(_ kind: MapperRecording.Kind, keeping: Bool) {
        // First, so nothing that saves or shows something on the way finds it still recording.
        recording.kind = nil
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        endOneKeyRecording()
        keyboardCapture?.stopCapture()
        switch kind {
        case .hold, .comboOutput: break
        case let .multiTap(count): endMultiTap(count, keeping: keeping)
        case .input:
            // Recording clears these first, so one present now was typed in this recording.
            if !keeping || inputSequence == nil, let savedInput {
                (inputLabel, inputSequence, inputKeyCode) = savedInput
            }
            clearPrompt()
            showRecordedInput()
        case .output:
            let typed = keeping && (outputSequence != nil || selectedSystemAction != nil)
            if !typed {
                if let savedOutput { output = savedOutput } else { outputLabel = "A" }
            }
            savedOutput = nil
            clearPrompt()
            if typed { autosaveCapturedMapping() }
        case .shiftedOutput:
            let typed = keeping && shiftedOutputSequence != nil
            if !typed {
                shiftedOutputLabel = savedShiftedOutputLabel
                shiftedOutputSequence = savedShiftedOutputSequence
            }
            savedShiftedOutputLabel = nil
            savedShiftedOutputSequence = nil
            clearPrompt()
            if typed { autosaveCapturedMapping() }
        }
    }

    private func endMultiTap(_ count: Int, keeping: Bool) {
        let typed = multiTapPendingSequence
        multiTapPendingSequence = nil
        guard let before = multiTapBefore else { return }
        multiTapBefore = nil
        if keeping, let typed {
            setMultiTapAction(convertSequenceToKanataFormat(typed), for: count)
            saveAddedBehavior()
        } else {
            setMultiTapAction(before.action, for: count)
            macroBehavior = before.macro
        }
    }

    /// The one capture every recording uses. If it cannot start, whatever was recording ends and says why.
    /// If the person goes to another app, it ends as it does when they choose another key.
    private func recorder() -> KeyboardCapture {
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
        recording.kind != nil || change != nil
    }

    /// Hold, a combo's output or a multi-tap.
    var isRecordingAddedBehavior: Bool {
        recording.kind.map { Recorded($0) == .addedBehavior } ?? false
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
        keyboardCapture?.stopCapture()
        keyboardCapture = nil
    }
}
