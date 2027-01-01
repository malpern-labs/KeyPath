import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

// MapperActionTypes (AppLaunchInfo, AppConditionInfo, SystemActionInfo)
// are defined in MapperActionTypes.swift

// MARK: - Mapper View Model

@Observable
@MainActor
class MapperViewModel {
    var onRemapApplied: ((UInt16, String, RuleCollectionsManager.RemapUndo) -> Void)?
    var inputLabel: String = "A"
    /// What the tap does.
    var output = ChosenOutput(label: "A", .keys(MapperViewModel.defaultAKeySequence))
    var shiftedOutputLabel: String?
    /// Whether the current shifted output is the system default (not a custom override)
    var isShiftedOutputDefault = false
    var isRecordingInput = false
    var isRecordingOutput = false
    var isRecordingShiftedOutput = false
    /// Saves running now. One that ends does not hide another that is still running.
    private var savesRunning = 0
    @ObservationIgnored private var waitingForSaves: [CheckedContinuation<Void, Never>] = []
    var isSaving: Bool {
        savesRunning > 0
    }

    /// The change being made in the first view, if one is.
    var change: KeyChange?
    var statusMessage: String? {
        didSet {
            if statusMessage != oldValue { statusUndo = nil }
            // Any newer message ends the one that was waiting, and its practice.
            guard statusMessage != lastingStatus else { return }
            lastingStatus = nil
            tryIt = nil
            isPracticing = false
        }
    }

    var statusIsError = false
    private var statusDismissTask: Task<Void, Never>?
    /// The message that stays until it is answered, if one was shown.
    private var lastingStatus: String?
    /// The save of a recording that has ended, which reads the editor while it runs.
    @ObservationIgnored var autosave: Task<Void, Never>?
    /// Undoes the change just saved, until the message about it takes it. Set by the
    /// overlay, which owns the undo history.
    @ObservationIgnored var undoLastRemap: PendingUndo?
    /// Whether the message on screen waits for Undo or Dismiss. Any newer
    /// message replaces it, so Undo never belongs to an older change.
    var statusWaitsForAnswer: Bool {
        statusMessage != nil && statusMessage == lastingStatus
    }

    /// Practice for the behavior the waiting message is about.
    private(set) var tryIt: MapperTryIt?
    /// Whether the practice key is showing, rather than only offered.
    private(set) var isPracticing = false
    /// Undoes the change the message is about, and no other.
    private(set) var statusUndo: PendingUndo?

    var currentLayer: String = "base"
    var availableLayers: [String] = ["base", "nav"]
    /// Whether the URL input dialog is visible
    var showingURLDialog = false
    /// A picked script waiting for the user to allow scripts at all.
    var scriptAwaitingPermission: PickedScript?
    /// Text input for URL dialog
    var urlInputText = ""

    // MARK: - Output-Type Picker (Overlay) Navigation State

    /// Which page the overlay output-type picker is showing.
    ///
    /// The picker is an iPhone-style drill-down — the root list and each
    /// sub-list (System Action / Launch App / Go to Layer) are separate pages
    /// that slide over one another inside a *stable* popover frame. This
    /// deliberately replaced inline expansion: growing the popover's height
    /// forced the hoisted window-anchored layer to re-measure and reposition on
    /// every toggle, which fought SwiftUI's preference/position machinery and
    /// left the expandable rows unresponsive. Swapping pages in a fixed frame
    /// avoids all of that.
    ///
    /// It lives on the view model (not `@State` on the view) because the picker
    /// is rendered in that detached hoisted layer; `@State` mutated from there
    /// does not propagate back, whereas this shared `@Observable` reference does.
    enum OutputPickerPage: Equatable {
        case root
        case systemActions
        case launchApps
        case layers
    }

    var outputPickerPage: OutputPickerPage = .root
    /// The row the output picker edits, fixed when it opens. A URL, folder or
    /// script is chosen after the picker has closed, so this outlives it.
    var outputPickerTarget: MapperBehaviorRows.Kind = .tap
    /// Filter text for the Launch App sub-page's known-apps list. Lives here
    /// (not `@State` on the view) because the picker popover is hoisted; a
    /// `TextField` bound to view `@State` from that detached layer wouldn't
    /// propagate. Cleared each time the picker opens.
    var launchAppSearchText: String = ""

    /// Key code of the captured input (for overlay-style rendering)
    /// Default to 0 (A key) so the default state shows the A key selected
    var inputKeyCode: UInt16? = 0
    /// Apps that have a mapping for the currently selected input key
    var appsWithCurrentKeyMapping: [AppKeymap] = []

    // MARK: - Device Condition

    /// Selected device condition (nil = all keyboards)
    var selectedDeviceCondition: DeviceConditionInfo?

    // MARK: - App Condition (Delegated to AppConditionManager)

    /// Manager for app condition (precondition) selection
    var appConditionManager = AppConditionManager()

    /// Legacy accessor for selectedAppCondition
    var selectedAppCondition: AppConditionInfo? {
        get { appConditionManager.selectedAppCondition }
        set {
            appConditionManager.selectedAppCondition = newValue
            if newValue != nil {
                clearShiftedOutput()
                if tryIt != nil { dismissStatus() }
            }
        }
    }

    /// Counts finished Hold and multi-tap captures. Views save when it changes;
    /// a cancelled capture leaves it alone, so cancelling never writes.
    var committedBehaviorCaptures = 0

    // MARK: - Advanced Behavior (Delegated to AdvancedBehaviorManager)

    /// Manager for advanced key behaviors (hold, tap-dance, timing)
    /// Views should access advanced behavior properties through this manager.
    var advancedBehavior = AdvancedBehaviorManager()

    /// Legacy accessors for backward compatibility during migration
    /// These delegate to advancedBehavior and will be removed once views are updated
    var showAdvanced: Bool {
        get { advancedBehavior.showAdvanced }
        set { advancedBehavior.showAdvanced = newValue }
    }

    var holdAction: String {
        get { advancedBehavior.holdAction }
        set { advancedBehavior.holdAction = newValue }
    }

    var doubleTapAction: String {
        get { advancedBehavior.doubleTapAction }
        set { advancedBehavior.doubleTapAction = newValue }
    }

    var macroBehavior: MacroBehavior? {
        get { advancedBehavior.macroBehavior }
        set { advancedBehavior.macroBehavior = newValue }
    }

    var tappingTerm: Int {
        get { advancedBehavior.tappingTerm }
        set { advancedBehavior.tappingTerm = newValue }
    }

    var isRecordingHold: Bool {
        get { advancedBehavior.isRecordingHold }
        set { advancedBehavior.isRecordingHold = newValue }
    }

    var isRecordingDoubleTap: Bool {
        get { advancedBehavior.isRecordingDoubleTap }
        set { advancedBehavior.isRecordingDoubleTap = newValue }
    }

    var isRecordingComboOutput: Bool {
        get { advancedBehavior.isRecordingComboOutput }
        set { advancedBehavior.isRecordingComboOutput = newValue }
    }

    var isRecordingMacro: Bool {
        get { advancedBehavior.isRecordingMacro }
        set { advancedBehavior.isRecordingMacro = newValue }
    }

    var comboOutput: String {
        get { advancedBehavior.comboOutput }
        set { advancedBehavior.comboOutput = newValue }
    }

    var comboKeys: [String] {
        get { advancedBehavior.comboKeys }
        set { advancedBehavior.comboKeys = newValue }
    }

    /// Hold behavior type - use AdvancedBehaviorManager's type
    typealias HoldBehaviorType = AdvancedBehaviorManager.HoldBehaviorType

    var holdBehavior: HoldBehaviorType {
        get { advancedBehavior.holdBehavior }
        set { advancedBehavior.holdBehavior = newValue }
    }

    var customTapKeysText: String {
        get { advancedBehavior.customTapKeysText }
        set { advancedBehavior.customTapKeysText = newValue }
    }

    var tapDanceSteps: [(label: String, action: String, isRecording: Bool)] {
        get { advancedBehavior.tapDanceSteps }
        set { advancedBehavior.tapDanceSteps = newValue }
    }

    static let tapDanceLabels = AdvancedBehaviorManager.tapDanceLabels

    var showTimingAdvanced: Bool {
        get { advancedBehavior.showTimingAdvanced }
        set { advancedBehavior.showTimingAdvanced = newValue }
    }

    var tapTimeout: Int {
        get { advancedBehavior.tapTimeout }
        set { advancedBehavior.tapTimeout = newValue }
    }

    var holdTimeout: Int {
        get { advancedBehavior.holdTimeout }
        set { advancedBehavior.holdTimeout = newValue }
    }

    var showConflictDialog: Bool {
        get { advancedBehavior.showConflictDialog }
        set { advancedBehavior.showConflictDialog = newValue }
    }

    typealias ConflictType = AdvancedBehaviorManager.ConflictType

    var pendingConflictType: ConflictType? {
        get { advancedBehavior.pendingConflictType }
        set { advancedBehavior.pendingConflictType = newValue }
    }

    var pendingConflictField: String {
        get { advancedBehavior.pendingConflictField }
        set { advancedBehavior.pendingConflictField = newValue }
    }

    /// Default KeySequence for A key - used as initial value so save works without capturing input first
    static let defaultAKeySequence = KeySequence(
        keys: [KeyPress(baseKey: "a", modifiers: [], keyCode: 0)],
        captureMode: .single
    )
    @ObservationIgnored var inputSequence: KeySequence? = MapperViewModel.defaultAKeySequence
    @ObservationIgnored var shiftedOutputSequence: KeySequence?
    @ObservationIgnored var keyboardCapture: KeyboardCapture?
    @ObservationIgnored var appRuleLoad: Task<Void, Never>?
    @ObservationIgnored var removal: Task<Void, Never>?
    @ObservationIgnored var appKeymapStore = AppKeymapStore.shared
    @ObservationIgnored var simpleKeyCaptureMonitor: Any?
    @ObservationIgnored var simpleKeyCaptureToken: UUID?
    @ObservationIgnored var multiTapFinalizeTimer: Timer?
    @ObservationIgnored var multiTapPendingSequence: KeySequence?
    @ObservationIgnored var multiTapUpdateHandler: ((String) -> Void)?
    @ObservationIgnored var multiTapFinalizeHandler: ((String) -> Void)?
    @ObservationIgnored var multiTapStopHandler: (() -> Void)?
    @ObservationIgnored var multiTapCancelHandler: (() -> Void)?
    @ObservationIgnored var kanataManager: RuntimeCoordinator?
    var rulesManager: RuleCollectionsManager? {
        kanataManager?.rulesManager
    }

    @ObservationIgnored var finalizeTimer: Timer?
    /// ID of the last saved custom rule (for clearing/deleting)
    @ObservationIgnored var lastSavedRuleID: UUID?
    /// How many times each key was saved, by its place. Tells a removal that a newer choice came after it.
    @ObservationIgnored private var saveCounts: [SavePlace: Int] = [:]

    /// The key shown before another was being recorded, put back if none is.
    @ObservationIgnored var savedInput: (label: String, sequence: KeySequence?, keyCode: UInt16?)?
    /// State saved before starting output recording (for restore on cancel)
    @ObservationIgnored var savedOutput: ChosenOutput?
    /// What a pack's key does, while one part of it is being changed.
    @ObservationIgnored var packAnswer: KeyAnswer?
    @ObservationIgnored var savedShiftedOutputLabel: String?
    @ObservationIgnored var savedShiftedOutputSequence: KeySequence?
    @ObservationIgnored var savedMacroBehavior: MacroBehavior?

    /// Delay before finalizing a sequence capture (allows for multi-key sequences)
    @ObservationIgnored let sequenceFinalizeDelay: TimeInterval = 0.8

    /// Say something that changed more than the person asked for. It stays until
    /// they answer it, select another key or make another change.
    func showLastingStatus(_ message: String, tryIt: MapperTryIt? = nil) {
        statusDismissTask?.cancel()
        lastingStatus = message
        statusMessage = message
        statusIsError = false
        self.tryIt = tryIt
        isPracticing = false
        statusUndo = takeUndo()
    }

    /// Show the practice key in place of the message. Undo stays when the practice
    /// is for the change just saved.
    func startPractice(_ practice: MapperTryIt) {
        let undo = statusWaitsForAnswer && tryIt == practice ? statusUndo : nil
        undoLastRemap = undo
        showLastingStatus(practice.instruction, tryIt: practice)
        isPracticing = true
    }

    private func takeUndo() -> PendingUndo? {
        defer { undoLastRemap = nil }
        return undoLastRemap
    }

    /// The message goes at once, so a second click has nothing to undo.
    func undoFromStatus() {
        let undo = statusUndo
        dismissStatus()
        undo?.perform()
    }

    func dismissStatus() {
        statusDismissTask?.cancel()
        statusMessage = nil
    }

    /// Show a success status message that auto-dismisses after a delay
    func showTransientStatus(_ message: String, duration: Duration = .seconds(2), offersUndo: Bool = false) {
        dismissStatus()
        statusMessage = message
        statusIsError = false
        let undo = takeUndo()
        statusUndo = offersUndo ? undo : nil
        statusDismissTask = Task { @MainActor in
            try? await Task.sleep(for: duration)
            // A refusal shown meanwhile keeps its own time on screen.
            guard !Task.isCancelled, statusMessage == message else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                statusMessage = nil
            }
        }
    }

    /// Every save of a rule is between these two, whoever starts it.
    func beginSaving() {
        savesRunning += 1
    }

    func endSaving() {
        savesRunning -= 1
        guard !isSaving else { return }
        let waiting = waitingForSaves
        waitingForSaves = []
        waiting.forEach { $0.resume() }
    }

    struct SavePlace: Hashable {
        /// The key by its one name, however it was spelled.
        private let key: String
        let layer: RuleCollectionLayer
        private let app: String?

        init(input: String, layer: RuleCollectionLayer, app: String? = nil) {
            key = KanataKeyConverter.identity(of: input)
            self.layer = layer
            self.app = app
        }
    }

    func countSave(at place: SavePlace) {
        saveCounts[place, default: 0] += 1
    }

    /// A removal waits for a save still running, which would put the rule back.
    /// False when the same key was given something new while it waited.
    func canRemove(at place: SavePlace) async -> Bool {
        let count = saveCounts[place]
        await savesToFinish()
        return saveCounts[place] == count
    }

    func savesToFinish() async {
        while isSaving {
            await withCheckedContinuation { waitingForSaves.append($0) }
        }
    }

    func clearShiftedOutput() {
        shiftedOutputLabel = nil
        shiftedOutputSequence = nil
        isRecordingShiftedOutput = false
        isShiftedOutputDefault = false
    }

    func currentShiftedOutputKanataString() -> String? {
        // Don't save system default shift as a custom rule
        guard !isShiftedOutputDefault else { return nil }
        guard let shiftedOutputSequence else { return nil }
        let kanata = convertSequenceToKanataFormat(shiftedOutputSequence)
        return kanata.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : kanata
    }

    func toggleInputRecording() {
        if isRecordingInput {
            stopRecording()
        } else {
            // Stop output recording if active
            if isRecordingOutput || isRecordingShiftedOutput {
                stopRecording()
            }
            startInputRecording()
        }
    }

    func toggleOutputRecording() {
        if isRecordingOutput {
            stopRecording()
        } else {
            // Stop input recording if active
            if isRecordingInput || isRecordingShiftedOutput {
                stopRecording()
            }
            startOutputRecording()
        }
    }

    func toggleShiftedOutputRecording() {
        if isRecordingShiftedOutput {
            stopRecording()
        } else {
            if isRecordingInput || isRecordingOutput {
                stopRecording()
            }
            startShiftedOutputRecording()
        }
    }

    func toggleHoldRecording() {
        // Check for conflict: if tap-dance is set, show conflict dialog
        if checkHoldConflict() {
            pendingConflictType = .holdVsTapDance
            pendingConflictField = "hold"
            showConflictDialog = true
            return
        }

        if isRecordingHold {
            isRecordingHold = false
            stopSimpleKeyCapture()
        } else {
            startHoldCapture()
        }
    }

    func toggleDoubleTapRecording() {
        let previousMacro = macroBehavior
        // Clear macro if needed
        if macroBehavior?.isValid == true {
            macroBehavior = nil
        }

        // Check for conflict: if hold is set, show conflict dialog
        if advancedBehavior.checkTapDanceConflict() {
            pendingConflictType = .holdVsTapDance
            pendingConflictField = "doubleTap"
            showConflictDialog = true
            return
        }

        if isRecordingDoubleTap {
            isRecordingDoubleTap = false
            stopMultiTapSequenceCapture(finalize: true)
        } else {
            // Stop any other recording
            stopRecording()
            stopAllRecording()
            isRecordingDoubleTap = true
            let previousAction = doubleTapAction
            startMultiTapSequenceCapture(
                onUpdate: { [weak self] action in
                    self?.doubleTapAction = action
                },
                onFinalize: { [weak self] action in
                    self?.doubleTapAction = action
                    self?.committedBehaviorCaptures += 1
                },
                onCancel: { [weak self] in
                    self?.doubleTapAction = previousAction
                    self?.macroBehavior = previousMacro
                },
                onStop: { [weak self] in
                    self?.isRecordingDoubleTap = false
                }
            )
        }
    }

    func toggleComboOutputRecording() {
        if isRecordingComboOutput {
            isRecordingComboOutput = false
            stopSimpleKeyCapture()
        } else {
            // Stop any other recording
            stopRecording()
            isRecordingComboOutput = true
            startSimpleKeyCapture { [weak self] keyName in
                self?.comboOutput = keyName
                self?.isRecordingComboOutput = false
            }
        }
    }
}

/// One saved change that can be undone once, from its message or the Edit menu.
@MainActor
final class PendingUndo {
    private var action: (() -> Void)?
    /// Takes it off the undo history.
    var willPerform: ((PendingUndo) -> Void)?

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    func perform() {
        let action = action
        self.action = nil
        guard let action else { return }
        willPerform?(self)
        action()
    }
}
