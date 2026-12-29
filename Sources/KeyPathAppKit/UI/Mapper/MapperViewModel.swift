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
    var onRemapApplied: ((UInt16?, String, RuleCollectionsManager.RemapUndo) -> Void)?
    var inputLabel: String = "A"
    var outputLabel: String = "A"
    var shiftedOutputLabel: String?
    /// Whether the current shifted output is the system default (not a custom override)
    var isShiftedOutputDefault = false
    var isRecordingInput = false
    var isRecordingOutput = false
    var isRecordingShiftedOutput = false
    var isSaving = false
    var statusMessage: String? {
        didSet {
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
    /// Undoes the newest change. Set by the overlay, which owns the undo history.
    @ObservationIgnored var undoLastRemap: (() -> Void)?
    /// Whether the message on screen waits for Undo or Dismiss. Any newer
    /// message replaces it, so Undo never belongs to an older change.
    var statusWaitsForAnswer: Bool {
        statusMessage != nil && statusMessage == lastingStatus
    }

    /// Practice for the behavior the waiting message is about.
    private(set) var tryIt: MapperTryIt?
    /// Whether the practice key is showing, rather than only offered.
    private(set) var isPracticing = false
    /// Whether the waiting message is about the newest change, so Undo belongs beside it.
    private(set) var statusOffersUndo = false

    var currentLayer: String = "base"
    var availableLayers: [String] = ["base", "nav"]
    /// Selected app for launch action (nil = normal key output)
    var selectedApp: AppLaunchInfo?
    /// Selected system action (nil = normal key output)
    var selectedSystemAction: SystemActionInfo?
    /// Selected URL for web URL mapping (nil = normal key output)
    var selectedURL: String? {
        didSet {
            if selectedURL != oldValue {
                selectedURLFavicon = nil
            }
        }
    }

    /// Favicon for the selected URL
    var selectedURLFavicon: NSImage?
    /// Whether the URL input dialog is visible
    var showingURLDialog = false
    /// A picked script waiting for the user to allow scripts at all.
    var scriptAwaitingPermission: PickedScript?
    /// Text input for URL dialog
    var urlInputText = ""
    /// Selected folder path for folder-open mapping (nil = normal key output)
    var selectedFolder: (path: String, name: String?)?
    /// Selected script path for script-run mapping (nil = normal key output)
    var selectedScript: (path: String, name: String?)?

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
    var outputPickerIsShifted = false
    var outputPickerTarget: MapperBehaviorRows.Kind = .tap
    /// Selected layer name for "Go to Layer" output (nil = not a layer output).
    var selectedLayerOutput: String?
    /// Filter text for the Launch App sub-page's known-apps list. Lives here
    /// (not `@State` on the view) because the picker popover is hoisted; a
    /// `TextField` bound to view `@State` from that detached layer wouldn't
    /// propagate. Cleared each time the picker opens.
    var launchAppSearchText: String = ""

    /// Limit destructive actions to the exact saved rule opened for editing.
    @ObservationIgnored var loadedVacancy = false
    @ObservationIgnored var loadedRule: CustomRule? {
        didSet { loadedVacancy = false }
    }

    var presetRuleID: UUID?

    /// Key code of the captured input (for overlay-style rendering)
    /// Default to 0 (A key) so the default state shows the A key selected
    var inputKeyCode: UInt16? = 0 {
        didSet {
            if oldValue != inputKeyCode { presetRuleID = nil }
        }
    }

    /// Apps that have a mapping for the currently selected input key
    var appScopeInferred = false
    @ObservationIgnored var appPresetOverride: AppKeyOverride?
    var appsWithCurrentKeyMapping: [AppKeymap] = []

    // MARK: - Device Condition

    /// Selected device condition (nil = all keyboards)
    var selectedDeviceCondition: DeviceConditionInfo? {
        willSet {
            if selectedDeviceCondition != newValue { cancelOutputForScopeChange() }
        }
    }

    private func cancelOutputForScopeChange() {
        // Input capture infers its own scope from the key under the cursor.
        guard !isRecordingInput else { return }
        if isRecordingOutput || isRecordingShiftedOutput || advancedBehavior.isAnyRecording {
            stopRecording(replacingOutput: true)
            stopAllRecording()
        }
    }

    // MARK: - App Condition (Delegated to AppConditionManager)

    /// Manager for app condition (precondition) selection
    var appConditionManager = AppConditionManager()

    /// Picking an app is different from opening a preset, which supplies
    /// its own output and may be newer than the cached app list.
    func selectAppScope(_ scope: AppConditionInfo) {
        guard let input = currentInputKanataString(), !isRecordingInput else {
            selectedAppCondition = scope
            return
        }
        let map = appsWithCurrentKeyMapping.first { $0.mapping.bundleIdentifier == scope.bundleIdentifier }
        let existing = map?.overrides.first { KanataKeyConverter.isSameKey($0.inputKey, input) }
        let global = kanataManager.flatMap { storedRule(kanataManager: $0) }
        let fallback = global?.isEnabled == true ? global?.action.outputString : nil
        stopRecording(replacingOutput: true)
        stopAllRecording()
        presetRuleID = nil
        setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: input,
                             outputLabel: existing?.action.outputString ?? fallback ?? input)
        selectedAppCondition = scope
        appPresetOverride = existing
    }

    /// Legacy accessor for selectedAppCondition
    var selectedAppCondition: AppConditionInfo? {
        get { appConditionManager.selectedAppCondition }
        set {
            appScopeInferred = false
            if isRecordingInput { previousInput?.app = newValue }
            if appConditionManager.selectedAppCondition?.bundleIdentifier != newValue?.bundleIdentifier {
                appPresetOverride = nil
                let interrupted = isRecordingOutput || isRecordingShiftedOutput || advancedBehavior.isAnyRecording
                cancelOutputForScopeChange()
                if interrupted, let scope = newValue, let input = currentInputKanataString() {
                    let map = appsWithCurrentKeyMapping.first { $0.mapping.bundleIdentifier == scope.bundleIdentifier }
                    let action = map?.overrides.first { KanataKeyConverter.isSameKey($0.inputKey, input) }?.action
                    let fallback = kanataManager.flatMap { storedRule(kanataManager: $0) }?.action
                    presetRuleID = nil
                    setInputFromKeyClick(keyCode: inputKeyCode, inputLabel: input,
                                         outputLabel: (action ?? fallback)?.outputString ?? input)
                }
            }
            appConditionManager.selectedAppCondition = newValue
            if newValue != nil {
                clearShiftedOutput()
                if tryIt != nil { dismissStatus() }
            }
        }
    }

    /// Counts finished Hold and multi-tap captures. Views save when it changes;
    /// a cancelled capture leaves it alone, so cancelling never writes.
    @ObservationIgnored private var committedGeneration: Int?
    var committedBehaviorCaptures = 0 {
        didSet { committedGeneration = captureGeneration }
    }

    var behaviorCaptureIsCurrent: Bool {
        committedGeneration == captureGeneration
    }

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
    @ObservationIgnored var originalSequenceInput: (id: UUID, spelling: String)?
    @ObservationIgnored var inputSequence: KeySequence? = MapperViewModel.defaultAKeySequence
    @ObservationIgnored var outputSequence: KeySequence? = MapperViewModel.defaultAKeySequence
    @ObservationIgnored var shiftedOutputSequence: KeySequence?
    @ObservationIgnored var keyboardCapture: KeyboardCapture?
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

    @ObservationIgnored var pendingSaveToken: UUID?
    @ObservationIgnored var pendingCaptureSave: Task<Void, Never>?
    @ObservationIgnored var captureGeneration = 0
    @ObservationIgnored var finalizeTimer: Timer?
    /// ID of the last saved custom rule (for clearing/deleting)
    @ObservationIgnored var lastSavedRuleID: UUID?
    /// Original key context from overlay click (for reset after clear)
    @ObservationIgnored var originalInputKey: String?
    @ObservationIgnored var originalOutputKey: String?
    @ObservationIgnored var originalShiftedOutputKey: String?
    @ObservationIgnored var originalAppIdentifier: String?
    @ObservationIgnored var originalSystemActionIdentifier: String?
    @ObservationIgnored var originalURL: String?
    /// Original layer from overlay click
    @ObservationIgnored var originalLayer: String?

    /// State saved before starting output recording (for restore on cancel)
    @ObservationIgnored var previousInput: (code: UInt16?, sequence: KeySequence?, label: String, preset: UUID?, app: AppConditionInfo?)?
    @ObservationIgnored var restoreOutputDraft: (@MainActor (MapperViewModel) -> Void)?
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
        statusOffersUndo = true
    }

    /// Show the practice key in place of the message. Undo stays when the practice
    /// is for the change just saved.
    func startPractice(_ practice: MapperTryIt) {
        let isNewest = statusWaitsForAnswer && tryIt == practice && statusOffersUndo
        showLastingStatus(practice.instruction, tryIt: practice)
        isPracticing = true
        statusOffersUndo = isNewest
    }

    func dismissStatus() {
        statusDismissTask?.cancel()
        statusMessage = nil
    }

    /// Show a success status message that auto-dismisses after a delay
    func showTransientStatus(_ message: String, duration: Duration = .seconds(2)) {
        dismissStatus()
        statusMessage = message
        statusIsError = false
        statusDismissTask = Task { @MainActor in
            try? await Task.sleep(for: duration)
            // A refusal shown meanwhile keeps its own time on screen.
            guard !Task.isCancelled, statusMessage == message else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                statusMessage = nil
            }
        }
    }

    func clearShiftedOutput() {
        shiftedOutputLabel = nil
        shiftedOutputSequence = nil
        originalShiftedOutputKey = nil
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

    @ObservationIgnored var pendingRecordingStart: Task<Void, Never>?

    private func switchRecording(to target: CaptureTarget) {
        if pendingRecordingStart != nil {
            pendingRecordingStart?.cancel()
            pendingRecordingStart = nil
            return
        }
        let togglingOff = switch target {
        case .input: isRecordingInput
        case .output: isRecordingOutput
        case .shiftedOutput: isRecordingShiftedOutput
        }
        if isRecordingInput || isRecordingOutput || isRecordingShiftedOutput { stopRecording() }
        guard !togglingOff else { return }
        if advancedBehavior.isAnyRecording { stopAllRecording() }

        // Keep the originating editor intact while the last key is committed.
        guard let pendingCaptureSave else {
            beginRecording(target)
            return
        }
        let editor = editorIdentity
        pendingRecordingStart = Task { [weak self] in
            await pendingCaptureSave.value
            guard let self, !Task.isCancelled else { return }
            pendingRecordingStart = nil
            guard editor == editorIdentity, !statusIsError, !advancedBehavior.isAnyRecording else { return }
            beginRecording(target)
        }
    }

    private func beginRecording(_ target: CaptureTarget) {
        switch target {
        case .input: startInputRecording()
        case .output: startOutputRecording()
        case .shiftedOutput: startShiftedOutputRecording()
        }
    }

    func toggleInputRecording() {
        switchRecording(to: .input)
    }

    func toggleOutputRecording() {
        switchRecording(to: .output)
    }

    func toggleShiftedOutputRecording() {
        switchRecording(to: .shiftedOutput)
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

    /// Keep the tap editor stable until the queued save completes.
    func deferMultiTapStart(_ count: Int) -> Bool {
        if isRecordingOutput || isRecordingShiftedOutput { stopRecording() }
        guard let pendingCaptureSave else { return false }
        pendingRecordingStart?.cancel()
        let editor = editorIdentity
        pendingRecordingStart = Task { [weak self] in
            await pendingCaptureSave.value
            guard let self, !Task.isCancelled else { return }
            pendingRecordingStart = nil
            guard editorIdentity == editor, !statusIsError, !advancedBehavior.isAnyRecording else { return }
            toggleMultiTapRecording(for: count)
        }
        return true
    }

    func toggleDoubleTapRecording() {
        if !isRecordingDoubleTap, deferMultiTapStart(2) { return }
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
