import Combine
import Foundation
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// Orchestrates the auto-detect keyboard flow:
/// 1. Observes `HIDDeviceMonitor` for new connections
/// 2. Checks `DeviceLayoutBindingStore` for existing accepted binding → auto-switch
/// 3. No binding → runs `DeviceRecognitionService.recognize()` → shows toast
/// 4. No match → does nothing (user can still search manually)
@MainActor
@Observable
final class AutoDetectKeyboardController {
    static let shared = AutoDetectKeyboardController()

    struct ConnectedKeyboard: Identifiable, Equatable {
        enum Status: Equatable {
            case remembered
            case suggested
            case possibleMatch
            case importRequired
            case unrecognized
        }

        let event: HIDDeviceMonitor.HIDKeyboardEvent
        var keyboardName: String
        var detectedKeyboardName: String?
        var manufacturer: String?
        var layoutId: String?
        var qmkPath: String?
        var source: KeyboardDetectionIndex.Source?
        var matchType: KeyboardDetectionIndex.MatchType?
        var confidence: KeyboardDetectionIndex.Confidence?
        var status: Status

        var id: String {
            event.id
        }

        var vidPidKey: String {
            event.vidPidKey
        }

        var canActivateOverlay: Bool {
            layoutId != nil && status != .possibleMatch
        }

        var subtitle: String {
            switch status {
            case .remembered:
                return layoutId.flatMap { PhysicalLayout.find(id: $0)?.name } ?? String(localized: "Remembered keyboard")
            case .suggested:
                if let layoutId {
                    return PhysicalLayout.find(id: layoutId)?.name ?? String(localized: "Suggested layout")
                }
                return String(localized: "Suggested keyboard")
            case .possibleMatch:
                return detectedKeyboardName.map { String(localized: "Possible match: \($0)") } ?? String(localized: "Possible match")
            case .importRequired:
                return String(localized: "Import required")
            case .unrecognized:
                return String(localized: "Search for a layout")
            }
        }
    }

    enum ToastMode: Equatable {
        case autoSwitch
        case rememberKeyboard
        case importKeyboard
        case importingKeyboard
        case importSucceeded
        case importFailed
    }

    // MARK: - Toast State

    var showingToast = false
    var toastKeyboardName = ""
    var toastMode: ToastMode = .autoSwitch
    var toastConfidence: KeyboardDetectionIndex.Confidence = .high
    var toastErrorMessage: String?
    var pendingResult: DeviceRecognitionService.RecognitionResult?
    var connectedKeyboards: [ConnectedKeyboard] = []
    var activeKeyboardID: String?
    var isKeyboardSearchPresented = false
    var keyboardSearchQuery = ""

    // MARK: - Private

    private var connectCancellable: AnyCancellable?
    /// Plug-in toasts and sounds belong to the overlay, so they play only while
    /// it is on screen. Tracking runs from launch so Settings always knows
    /// which keyboards are connected.
    private var feedbackVisible = false
    private var disconnectCancellable: AnyCancellable?
    private var autoDismissTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    /// Tracks VID:PIDs of currently connected keyboards to avoid re-prompting.
    /// Cleared on disconnect so reconnecting the same keyboard triggers auto-switch.
    private var connectedVIDPIDs: Set<String> = []
    private var recognitionResultsByKeyboardID: [String: DeviceRecognitionService.RecognitionResult] = [:]
    private let defaults: UserDefaults
    private let bindingStore: DeviceLayoutBindingStore
    private let recognitionService: DeviceRecognitionService
    private let notificationCenter: NotificationCenter
    private let initialKeyboardEventsProvider: () -> [HIDDeviceMonitor.HIDKeyboardEvent]

    private static let layoutWithoutKeyboardKey = "AutoDetectKeyboardController.baselineLayoutId"

    init(
        bindingStore: DeviceLayoutBindingStore = .shared,
        recognitionService: DeviceRecognitionService = .shared,
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        initialKeyboardEventsProvider: @escaping () -> [HIDDeviceMonitor.HIDKeyboardEvent] = {
            let current = HIDDeviceMonitor.shared.connectedKeyboards
            return current.isEmpty ? HIDDeviceMonitor.currentKeyboardSnapshot() : current
        }
    ) {
        self.defaults = defaults
        self.bindingStore = bindingStore
        self.recognitionService = recognitionService
        self.notificationCenter = notificationCenter
        self.initialKeyboardEventsProvider = initialKeyboardEventsProvider
    }

    /// Called by the overlay as it appears and disappears.
    func setFeedbackVisible(_ visible: Bool) {
        feedbackVisible = visible
    }

    /// Starts tracking keyboards. Safe to call more than once: CompositionRoot
    /// starts it at launch and the overlay calls it again when it appears.
    func startObserving() {
        guard connectCancellable == nil else { return }
        // Use notifications (fire-once) instead of @Published (replays current value).
        // This prevents stale lastConnectedKeyboard from triggering on re-subscribe.
        connectCancellable = notificationCenter
            .publisher(for: .hidKeyboardConnected)
            .compactMap { $0.userInfo?["event"] as? HIDDeviceMonitor.HIDKeyboardEvent }
            .sink { [weak self] event in
                Task { @MainActor in
                    guard let self else { return }
                    await self.handleNewKeyboard(event, showFeedback: self.feedbackVisible)
                }
            }

        disconnectCancellable = notificationCenter
            .publisher(for: .hidKeyboardDisconnected)
            .compactMap { $0.userInfo?["event"] as? HIDDeviceMonitor.HIDKeyboardEvent }
            .sink { [weak self] event in
                Task { @MainActor in
                    self?.handleKeyboardDisconnected(event)
                }
            }

        let initialEvents = initialKeyboardEventsProvider()
        guard !initialEvents.isEmpty else { return }

        Task { @MainActor in
            for event in initialEvents {
                await handleNewKeyboard(event, showFeedback: false)
            }
        }
    }

    func stopObserving() {
        connectCancellable?.cancel()
        connectCancellable = nil
        disconnectCancellable?.cancel()
        disconnectCancellable = nil
    }

    // MARK: - Core Flow

    private func handleNewKeyboard(_ event: HIDDeviceMonitor.HIDKeyboardEvent, showFeedback: Bool = true) async {
        let vidPidKey = event.vidPidKey

        // Deduplicate while connected (don't re-prompt for already-connected device)
        guard !connectedVIDPIDs.contains(vidPidKey) else { return }
        connectedVIDPIDs.insert(vidPidKey)

        // Check for existing accepted binding → auto-switch silently
        if let binding = await bindingStore.binding(
            vendorID: event.vendorID,
            productID: event.productID
        ) {
            AppLogger.shared.log("🔌 [AutoDetect] Known keyboard \(binding.keyboardName) — auto-switching to \(binding.layoutId)")
            upsertConnectedKeyboard(
                ConnectedKeyboard(
                    event: event,
                    keyboardName: binding.keyboardName,
                    manufacturer: nil,
                    layoutId: binding.layoutId,
                    qmkPath: nil,
                    source: .override,
                    matchType: .exactVIDPID,
                    confidence: .high,
                    status: .remembered
                ),
                makeActive: true
            )
            showActiveKeyboard()
            if showFeedback {
                SoundPlayer.shared.playDeviceConnectedSound()
                showAutoSwitchToast(keyboardName: binding.keyboardName)
            }
            return
        }

        // No binding → try to recognize
        guard let result = await recognitionService.recognize(event: event) else {
            AppLogger.shared.log("🔌 [AutoDetect] No keyboard match for \(event.productName) (\(vidPidKey))")
            upsertConnectedKeyboard(
                ConnectedKeyboard(
                    event: event,
                    keyboardName: event.productName,
                    detectedKeyboardName: nil,
                    manufacturer: nil,
                    layoutId: nil,
                    qmkPath: nil,
                    source: nil,
                    matchType: nil,
                    confidence: nil,
                    status: .unrecognized
                ),
                makeActive: true
            )
            showActiveKeyboard()
            return
        }

        recognitionResultsByKeyboardID[event.id] = result

        AppLogger.shared.log(
            "🔌 [AutoDetect] Recognized \(result.keyboardName) (built-in: \(result.isBuiltIn), path: \(result.qmkPath ?? "none"), source: \(result.source.rawValue), match: \(result.matchType.rawValue))"
        )

        let keyboardStatus: ConnectedKeyboard.Status = if result.confidence == .low {
            .possibleMatch
        } else if result.isBuiltIn {
            .suggested
        } else {
            .importRequired
        }

        upsertConnectedKeyboard(
            ConnectedKeyboard(
                event: event,
                keyboardName: result.confidence == .low ? event.productName : result.keyboardName,
                detectedKeyboardName: result.keyboardName,
                manufacturer: result.manufacturer,
                layoutId: result.layoutId,
                qmkPath: result.qmkPath,
                source: result.source,
                matchType: result.matchType,
                confidence: result.confidence,
                status: keyboardStatus
            ),
            makeActive: result.confidence == .high
        )

        if result.confidence == .low {
            AppLogger.shared.log("🔌 [AutoDetect] Keeping possible match for review only: \(event.productName) → \(result.keyboardName)")
            return
        }

        showActiveKeyboard()

        // Show confirmation toast
        if showFeedback {
            SoundPlayer.shared.playDeviceConnectedSound()
            pendingResult = result
            toastKeyboardName = result.keyboardName
            toastMode = result.isBuiltIn ? .rememberKeyboard : .importKeyboard
            toastConfidence = result.confidence
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
                showingToast = true
            }
            scheduleAutoDismiss(seconds: 8)
        }
    }

    private func handleKeyboardDisconnected(_ event: HIDDeviceMonitor.HIDKeyboardEvent) {
        connectedVIDPIDs.remove(event.vidPidKey)
        recognitionResultsByKeyboardID.removeValue(forKey: event.id)
        connectedKeyboards.removeAll { $0.id == event.id }
        if activeKeyboardID == event.id {
            activeKeyboardID = connectedKeyboards.last(where: \.canActivateOverlay)?.id
            showActiveKeyboard()
        }
        if feedbackVisible {
            SoundPlayer.shared.playDeviceDisconnectedSound()
        }
    }

    #if DEBUG
        func handleConnectedKeyboardForTesting(
            _ event: HIDDeviceMonitor.HIDKeyboardEvent,
            showFeedback: Bool = true
        ) async {
            await handleNewKeyboard(event, showFeedback: showFeedback)
        }

        func handleDisconnectedKeyboardForTesting(_ event: HIDDeviceMonitor.HIDKeyboardEvent) {
            handleKeyboardDisconnected(event)
        }
    #endif

    // MARK: - User Actions

    func acceptDetection() {
        if toastMode == .importFailed {
            presentKeyboardSearch(for: pendingResult?.deviceEvent.id)
            clearToast(cancelImport: false)
            return
        }

        guard let result = pendingResult else { return }
        autoDismissTask?.cancel()

        if result.isBuiltIn, let layoutId = result.layoutId {
            // Built-in layout is already selected on connect; accept persists it.
            remember(layoutId, for: result.deviceEvent, named: result.keyboardName)
            AppLogger.shared.log("🔌 [AutoDetect] Accepted built-in layout: \(layoutId)")
            clearToast(cancelImport: false)
        } else {
            // QMK import needed — run inline
            performQMKImport(result: result)
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
                showingToast = true
            }
        }
    }

    func dismissToast() {
        clearToast(cancelImport: true)
    }

    func selectKeyboard(_ keyboardID: String) {
        guard let keyboard = connectedKeyboards.first(where: { $0.id == keyboardID }) else { return }
        activeKeyboardID = keyboardID

        showActiveKeyboard()

        // A possible match has a layout too, but only a person can say it is the right one.
        if keyboard.canActivateOverlay {
            return
        } else if keyboard.status == .importRequired,
                  let result = recognitionResultsByKeyboardID[keyboardID]
        {
            pendingResult = result
            toastKeyboardName = result.keyboardName
            toastMode = .importKeyboard
            toastConfidence = result.confidence
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
                showingToast = true
            }
            scheduleAutoDismiss(seconds: 8)
        } else if keyboard.status == .possibleMatch || keyboard.status == .unrecognized {
            presentKeyboardSearch(for: keyboardID)
        }
    }

    func presentKeyboardSearch(for keyboardID: String? = nil) {
        let keyboard = keyboardID.flatMap { id in
            connectedKeyboards.first(where: { $0.id == id })
        } ?? activeKeyboard.flatMap { active in
            connectedKeyboards.first(where: { $0.id == active.id })
        }
        keyboardSearchQuery = keyboard?.event.productName ?? keyboard?.keyboardName ?? ""
        isKeyboardSearchPresented = true
    }

    func dismissKeyboardSearch() {
        isKeyboardSearchPresented = false
    }

    /// Choose the keyboard shown on screen, wherever that is done, and remember it for the
    /// keyboard in use.
    func selectLayout(_ layoutId: String) {
        guard PhysicalLayout.find(id: layoutId) != nil else { return }
        if let keyboard = activeKeyboard {
            remember(layoutId, for: keyboard.event, named: keyboard.keyboardName)
        } else {
            layoutWithoutKeyboard = layoutId
        }
        showActiveKeyboard()
    }

    /// At launch, once: the keyboard built into this Mac, unless another was chosen.
    func chooseBuiltInLayoutOnce(recommended: @autoclosure () -> String) {
        let doneKey = "keypath.layoutRefinedAtStartup"
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        let stored = defaults.string(forKey: LayoutPreferences.layoutIdKey)
        guard let layoutId = KeyboardTypeDetector.refinedLayoutId(stored: stored, recommended: recommended()) else { return }
        layoutWithoutKeyboard = layoutId
        showActiveKeyboard()
        AppLogger.shared.info("⌨️ [AutoDetect] Refined keyboard layout to \(layoutId) from the I/O Registry")
    }

    /// The one place that changes the keyboard shown. It follows the keyboard in use, and returns
    /// to what was shown before when that one is unplugged or not known.
    private func showActiveKeyboard() {
        let shown = defaults.string(forKey: LayoutPreferences.layoutIdKey) ?? LayoutPreferences.defaultLayoutId
        if defaults.string(forKey: Self.layoutWithoutKeyboardKey) == nil { layoutWithoutKeyboard = shown }
        let keyboard = activeKeyboard.flatMap { $0.canActivateOverlay ? $0.layoutId : nil }
        let layoutId = keyboard ?? layoutWithoutKeyboard
        if layoutId != shown { defaults.set(layoutId, forKey: LayoutPreferences.layoutIdKey) }
    }

    private var layoutWithoutKeyboard: String {
        get { defaults.string(forKey: Self.layoutWithoutKeyboardKey) ?? LayoutPreferences.defaultLayoutId }
        set { defaults.set(newValue, forKey: Self.layoutWithoutKeyboardKey) }
    }

    func forgetKeyboard(_ keyboardID: String) {
        guard let keyboard = connectedKeyboards.first(where: { $0.id == keyboardID }) else { return }

        Task {
            do {
                try await bindingStore.removeBinding(
                    vendorID: keyboard.event.vendorID,
                    productID: keyboard.event.productID
                )
            } catch {
                AppLogger.shared.warn("🔌 [AutoDetect] Failed to remove binding for \(keyboard.keyboardName): \(error.localizedDescription)")
            }
        }

        if let result = recognitionResultsByKeyboardID[keyboardID] {
            if result.confidence == .low {
                updateKeyboardStatus(
                    eventID: keyboardID,
                    status: .possibleMatch,
                    layoutId: result.layoutId,
                    confidence: result.confidence
                )
            } else if result.isBuiltIn {
                updateKeyboardStatus(
                    eventID: keyboardID,
                    status: .suggested,
                    layoutId: result.layoutId,
                    confidence: result.confidence
                )
            } else {
                updateKeyboardStatus(
                    eventID: keyboardID,
                    status: .importRequired,
                    layoutId: nil,
                    confidence: result.confidence
                )
            }
        } else {
            updateKeyboardStatus(
                eventID: keyboardID,
                status: .unrecognized,
                layoutId: nil,
                confidence: nil
            )
        }
        showActiveKeyboard()
    }

    var activeKeyboard: ConnectedKeyboard? {
        guard let activeKeyboardID else { return nil }
        return connectedKeyboards.first(where: { $0.id == activeKeyboardID })
    }

    private func clearToast(cancelImport: Bool) {
        autoDismissTask?.cancel()
        if cancelImport {
            importTask?.cancel()
        }
        withAnimation(.easeOut(duration: 0.25)) {
            showingToast = false
        }
        pendingResult = nil
        toastErrorMessage = nil
    }

    // MARK: - Helpers

    private func showAutoSwitchToast(keyboardName: String) {
        toastKeyboardName = keyboardName
        toastMode = .autoSwitch
        toastConfidence = .high
        toastErrorMessage = nil
        withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
            showingToast = true
        }
        scheduleAutoDismiss(seconds: 3)
    }

    private func scheduleAutoDismiss(seconds: TimeInterval) {
        autoDismissTask?.cancel()
        autoDismissTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func remember(_ layoutId: String, for event: HIDDeviceMonitor.HIDKeyboardEvent, named name: String) {
        let binding = DeviceLayoutBindingStore.Binding(
            vendorProductKey: event.vidPidKey, layoutId: layoutId, keyboardName: name, acceptedAt: Date()
        )
        Task {
            do {
                try await bindingStore.saveBinding(binding)
            } catch {
                AppLogger.shared.warnUnlessQuietTest("🔌 [AutoDetect] Failed to save binding for \(name): \(error.localizedDescription)")
            }
        }
        markKeyboardAsRemembered(eventID: event.id, layoutId: layoutId)
    }

    private func upsertConnectedKeyboard(_ keyboard: ConnectedKeyboard, makeActive: Bool) {
        if let existingIndex = connectedKeyboards.firstIndex(where: { $0.id == keyboard.id }) {
            connectedKeyboards[existingIndex] = keyboard
        } else {
            connectedKeyboards.append(keyboard)
        }

        if makeActive {
            activeKeyboardID = keyboard.id
        }
    }

    private func markKeyboardAsRemembered(eventID: String, layoutId: String) {
        guard let index = connectedKeyboards.firstIndex(where: { $0.id == eventID }) else { return }
        connectedKeyboards[index].layoutId = layoutId
        connectedKeyboards[index].status = .remembered
        connectedKeyboards[index].confidence = .high
        connectedKeyboards[index].detectedKeyboardName = connectedKeyboards[index].keyboardName
    }

    private func updateKeyboardStatus(
        eventID: String,
        status: ConnectedKeyboard.Status,
        layoutId: String?,
        confidence: KeyboardDetectionIndex.Confidence?
    ) {
        guard let index = connectedKeyboards.firstIndex(where: { $0.id == eventID }) else { return }
        connectedKeyboards[index].layoutId = layoutId
        connectedKeyboards[index].status = status
        connectedKeyboards[index].confidence = confidence
    }

    // MARK: - QMK Import

    private func performQMKImport(result: DeviceRecognitionService.RecognitionResult) {
        guard let qmkPath = result.qmkPath else {
            AppLogger.shared.warn("🔌 [AutoDetect] Missing QMK path for '\(result.keyboardName)'")
            return
        }

        toastKeyboardName = result.keyboardName
        toastMode = .importingKeyboard
        toastConfidence = result.confidence
        toastErrorMessage = nil

        importTask = Task {
            do {
                let jsonData = try await QMKKeyboardDatabase.shared.fetchKeyboardData(byPath: qmkPath)
                guard !Task.isCancelled else { return }

                let info = try JSONDecoder().decode(QMKLayoutParser.QMKKeyboardInfo.self, from: jsonData)

                guard !info.layouts.isEmpty else {
                    AppLogger.shared.warn("🔌 [AutoDetect] No layout definitions found for '\(result.keyboardName)'")
                    return
                }

                let layoutId = "custom-\(UUID().uuidString)"

                // Try keymap-based parsing first, fall back to row-based
                let parseResult: QMKLayoutParser.ParseResult
                var cachedKeymapTokens: [String]?

                if let keymapTokens = await QMKKeyboardDatabase.shared.fetchDefaultKeymap(keyboardPath: qmkPath),
                   let keymapResult = QMKLayoutParser.parseWithKeymap(
                       data: jsonData,
                       keymapTokens: keymapTokens,
                       idOverride: layoutId,
                       nameOverride: result.keyboardName
                   )
                {
                    parseResult = keymapResult
                    cachedKeymapTokens = keymapTokens
                } else if let positionResult = QMKLayoutParser.parseByPositionWithQuality(
                    data: jsonData,
                    idOverride: layoutId,
                    nameOverride: result.keyboardName
                ) {
                    parseResult = positionResult
                } else {
                    AppLogger.shared.warn("🔌 [AutoDetect] Failed to parse layout for '\(result.keyboardName)'")
                    return
                }

                guard !Task.isCancelled else { return }

                let layoutName = "\(result.keyboardName)\(result.manufacturer.map { " by \($0)" } ?? "")"
                let sourceURL = "https://keyboards.qmk.fm/v1/keyboards/\(qmkPath)/info.json"

                await QMKImportService.shared.saveCustomLayout(
                    layout: parseResult.layout,
                    name: layoutName,
                    sourceURL: sourceURL,
                    layoutJSON: jsonData,
                    layoutVariant: nil,
                    defaultKeymap: cachedKeymapTokens,
                    keyboardPath: qmkPath,
                    replacingQMKImport: true
                )

                guard !Task.isCancelled else { return }

                // Switch to the imported layout and save the binding
                remember(parseResult.layout.id, for: result.deviceEvent, named: result.keyboardName)
                showActiveKeyboard()
                AppLogger.shared.log("🔌 [AutoDetect] Imported and selected QMK layout: \(layoutName)")
                toastMode = .importSucceeded
                toastErrorMessage = nil
                scheduleAutoDismiss(seconds: 3)

            } catch is CancellationError {
                AppLogger.shared.log("🔌 [AutoDetect] QMK import cancelled for '\(result.keyboardName)'")
            } catch {
                AppLogger.shared.warn("🔌 [AutoDetect] QMK import failed for '\(result.keyboardName)': \(error.localizedDescription)")
                toastMode = .importFailed
                toastErrorMessage = error.localizedDescription
                toastConfidence = result.confidence
                withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
                    showingToast = true
                }
            }
        }
    }
}
