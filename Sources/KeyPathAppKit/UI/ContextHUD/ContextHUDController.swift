import AppKit
import KeyPathCore
import KeyPathRulesCore
import Observation
import SwiftUI

/// Singleton controller for the Context HUD floating window.
/// Listens for layer changes and shows a compact, auto-dismissing HUD
/// with available key mappings for the current context.
@MainActor
final class ContextHUDController {
    static let shared = ContextHUDController()

    var window: ContextHUDWindow?
    var hostingView: NSHostingView<ContextHUDView>?
    let preferences: PreferencesService
    let viewModel: ContextHUDViewModel
    let layerKeyMapper = LayerKeyMapper.shared
    let kindaVimStateAdapter = KindaVimStateAdapter.shared
    var hasStartedKindaVimStateMonitoring = false

    var kindaVimPackInstalled = false

    var isDismissing = false
    // Invalidate queued presentation and animation callbacks on each show or dismissal.
    var presentationGeneration: UInt64 = 0
    var frontmostBundleID: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var windowManagerMenu: () -> WindowManagerMenu? = { WindowManagerMenuService.shared.menu }
    var layerMapTask: Task<Void, Never>?
    private var layerObserver: NotificationCenter.ObservationToken?
    private var keyInputObserver: NotificationCenter.ObservationToken?
    private var holdObserver: NotificationCenter.ObservationToken?
    private var sequenceObserver: NotificationCenter.ObservationToken?
    var sequenceHintTask: Task<Void, Never>?
    var sequenceHints = SequenceHintTimeline()
    var canShowSequenceHints: Bool {
        preferences.sequenceHintsEnabled && !isSuppressedForApp
    }

    private var previousLayer: String = "base"
    private var previousLayerSource: KanataLayerChange.Source?

    var holdLabelCache: [String: [UInt16: String]] = [:]
    var cachedEnabledCollections: [RuleCollection]?
    var shortcutCatalog = ShortcutCatalog()
    var catalogGeneration = 0

    private let oneShotOverride = OneShotLayerOverrideState(
        timeoutDuration: .seconds(5)
    )

    var precomputeTask: Task<Void, Never>?

    // MARK: - Backtick cheat-sheet trigger

    var backtickMonitor: Any?
    var cheatSheetDismissKeyMonitor: Any?
    var cheatSheetDismissClickMonitor: Any?
    var cheatSheetVisible = false

    private init() {
        preferences = .shared
        viewModel = ContextHUDViewModel(defaults: preferences.persistenceDefaults)
        setupNotificationObservers()
        observeHintPreferences()
        Task { @MainActor in await self.refreshKindaVimPackInstalled() }
        startBacktickMonitor()
        AppLogger.shared.log("🎯 [ContextHUD] Controller initialized")
    }

    /// Test-only initializer that skips notification observers
    init(testMode: Bool, preferences: PreferencesService) {
        self.preferences = preferences
        viewModel = ContextHUDViewModel(defaults: preferences.persistenceDefaults)
        if testMode { frontmostBundleID = { nil } }
        if !testMode {
            setupNotificationObservers()
        }
        AppLogger.shared.log("🎯 [ContextHUD] Controller initialized (testMode: \(testMode))")
    }

    // MARK: - Notification Observers

    private func setupNotificationObservers() {
        NotificationCenter.default.addObserver(
            forName: .installedPacksChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                await self.refreshKindaVimPackInstalled()
            }
        }

        layerObserver = NotificationCenter.default.addObserver(for: KanataLayerChange.self) { [weak self] change in
            self?.handleLayerChange(change.layerName, source: change.source)
        }

        keyInputObserver = NotificationCenter.default.addObserver(for: KanataObservedKeyInput.self) { [weak self] observation in
            self?.handleKeyInput(key: observation.key, action: observation.action.rawValue)
        }

        // Deliver these in engine order, including completion in the same read.
        sequenceObserver = NotificationCenter.default.addObserver(for: KanataSequenceChange.self) { [weak self] change in
            self?.handleSequenceChange(change)
        }

        holdObserver = NotificationCenter.default.addObserver(for: KanataHoldActivation.self) { [weak self] activation in
            self?.handleHoldActivated(key: activation.key, action: activation.action)
        }

        NotificationCenter.default.addObserver(
            forName: .kanataConfigChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                AppLogger.shared.info("🎯 [ContextHUD] Config changed - invalidating cache")
                self.clearSequenceHints()
                self.invalidateShortcutCatalog()
                await self.layerKeyMapper.invalidateCache()
                // Re-precompute after debounce to avoid thrashing
                self.precomputeNavLayer(debounce: true)
            }
        }

        NotificationCenter.default.addObserver(
            forName: .vimKeyNameStyleChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let collections = self.cachedEnabledCollections else { return }
                self.shortcutCatalog = ShortcutCatalog(collections: collections, defaults: self.preferences.persistenceDefaults)
                if let hint = self.sequenceHints.visible { self.presentHint(hint, refreshLabels: true) }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .ruleCollectionsChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.invalidateShortcutCatalog()
                self.precomputeNavLayer(debounce: true)
            }
        }
    }

    private func observeHintPreferences() {
        let preferences = preferences
        Task { [weak self] in
            let changes = Observations {
                (preferences.contextHUDDisplayMode.showsShortcutList, preferences.sequenceHintsEnabled)
            }
            for await (showsLayers, showsSequences) in changes {
                guard let self else { return }
                if !showsSequences { clearSequenceHints() }
                if showsLayers || (showsSequences && cachedEnabledCollections == nil) {
                    precomputeNavLayer()
                } else if !showsLayers {
                    precomputeTask?.cancel()
                    precomputeTask = nil
                }
                if !showsLayers { stopLayerHints() }
            }
        }
    }

    // MARK: - Layer Change Handling

    /// Layer preferences never own a sequence or the backtick cheat sheet.
    func stopLayerHints() {
        guard previousLayer != "base" || layerMapTask != nil else { return }
        previousLayer = "base"
        previousLayerSource = nil
        oneShotOverride.clear()
        layerMapTask?.cancel()
        layerMapTask = nil
        if !sequenceHints.isActive, !cheatSheetVisible { fadeOut() }
    }

    func handleLayerChange(_ layerName: String, source: KanataLayerChange.Source?) {
        let normalized = layerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        AppLogger.shared.debug("🎯 [ContextHUD] handleLayerChange: '\(layerName)' normalized='\(normalized)' source=\(source?.rawValue ?? "nil") prev='\(previousLayer)'")

        // An active sequence owns this window through its final one-shot.
        // Layer changes can arrive on the way into or out of any page.
        guard !sequenceHints.isActive else { return }

        // Check display mode preference
        guard preferences.contextHUDDisplayMode.showsShortcutList else {
            return
        }

        // Until the current rules arrive, honor engine changes without
        // assuming that the saved one-key preference is active.
        if let source {
            let triggerMode = cachedEnabledCollections.map { preferences.navigationMode(in: $0) } ?? .holdToShow
            switch source {
            case .push:
                // One-shot override is only needed in tap-to-toggle mode.
                // In hold-to-show mode, push layer events should not block the
                // subsequent Kanata "base" event on release.
                if triggerMode == .tapToToggle {
                    if normalized == "base" {
                        oneShotOverride.clear()
                    } else {
                        oneShotOverride.activate(normalized)
                    }
                } else if normalized == "base" {
                    oneShotOverride.clear()
                }
            case .kanata:
                if normalized == "base" {
                    // Always honor Kanata's return-to-base signal.
                    // Ignoring this causes the HUD to get stuck on nav.
                    oneShotOverride.clear()
                } else if triggerMode == .tapToToggle,
                          oneShotOverride.shouldIgnoreKanataUpdate(normalizedLayer: normalized)
                {
                    return
                }
            }
        }

        previousLayerSource = source
        // Skip if no actual layer change
        guard normalized != previousLayer.lowercased() else { return }
        previousLayer = layerName

        // Base layer → dismiss (layer deactivated via hold release or one-shot consumption)
        if normalized == "base" {
            // Kick off background precompute on first base event (Kanata is ready)
            if precomputeTask == nil {
                precomputeNavLayer()
            }
            dismiss()
            return
        }

        // Non-base layer → show HUD with key data
        showForLayer(layerName)
    }

    func handleKeyInput(key: String?, action: String?) {
        guard let key else { return }

        if let keyCode = KeyboardVisualizationViewModel.kanataNameToKeyCode(key) {
            if action == "press" {
                viewModel.pressedKeyCodes.insert(keyCode)
            } else if action == "release" {
                viewModel.pressedKeyCodes.remove(keyCode)
                if viewModel.activeHoldLabels.removeValue(forKey: keyCode) != nil { resizeForBadges() }
            }
        }

        guard action == "press", !sequenceHints.isActive else { return }

        // The user already knows this shortcut. Never show a late list after
        // a fast press or while a cold layer map is still loading.
        if !KanataKeyCodeMap.isModifier(key), previousLayer.lowercased() != "launcher" {
            layerMapTask?.cancel()
            layerMapTask = nil
        }

        // Clear one-shot override on non-modifier key press
        if let overrideLayer = oneShotOverride.clearOnKeyPress(key) {
            AppLogger.shared.debug("🎯 [ContextHUD] Clearing one-shot override '\(overrideLayer)' on key press: \(key)")
        }

        if KanataKeyCodeMap.keyCode(for: key) == 53 {
            // Let the next legacy announcement of this layer trigger the HUD again.
            if previousLayerSource == .push {
                previousLayer = "base"
                previousLayerSource = nil
            }
            dismiss()
        }
    }

    func handleHoldActivated(key: String?, action: String?) {
        guard let key, let action else { return }
        guard let keyCode = KeyboardVisualizationViewModel.kanataNameToKeyCode(key) else { return }
        let displayLabel = KeyboardVisualizationViewModel.actionToDisplayLabel(action)
        viewModel.activeHoldLabels[keyCode] = displayLabel
        resizeForBadges()
    }

    private func resizeForBadges() {
        if isVisible, !isDismissing, viewModel.sequenceHint == nil, viewModel.style == .shortcuts {
            positionWindow()
        }
    }

    /// Whether the HUD window is currently visible (internal for testing)
    var isVisible: Bool {
        window?.isVisible ?? false
    }

    /// The current previous layer (internal for testing)
    var currentPreviousLayer: String {
        previousLayer
    }

    /// The view model (internal for testing)
    var testViewModel: ContextHUDViewModel {
        viewModel
    }

    /// Reset state for testing
    func resetForTesting() {
        clearSequenceHints()
        previousLayer = "base"
        previousLayerSource = nil
        holdLabelCache.removeAll()
        cachedEnabledCollections = nil
        precomputeTask?.cancel()
        precomputeTask = nil
        presentationGeneration &+= 1
        isDismissing = false
        layerMapTask?.cancel()
        layerMapTask = nil
        if hasStartedKindaVimStateMonitoring {
            kindaVimStateAdapter.stopMonitoring()
            hasStartedKindaVimStateMonitoring = false
        }
        window?.orderOut(nil)
        window = nil
        hostingView = nil
        viewModel.clear()
    }

    // MARK: - Collection Cache

    func invalidateShortcutCatalog() {
        oneShotOverride.clear()
        layerMapTask?.cancel()
        layerMapTask = nil
        catalogGeneration &+= 1
        holdLabelCache.removeAll()
        cachedEnabledCollections = nil
        shortcutCatalog = ShortcutCatalog()
    }

    func loadEnabledCollections() async -> [RuleCollection]? {
        if let cached = cachedEnabledCollections {
            return cached
        }
        let generation = catalogGeneration
        let rules = await RuleCollectionStore.shared.loadCollections()
        let custom = await CustomRulesStore.shared.loadRules()
        let all = rules + custom.asRuleCollections()
        guard !Task.isCancelled, generation == catalogGeneration else { return nil }
        let enabled = all.filter(\.isEnabled)
        cachedEnabledCollections = enabled
        shortcutCatalog = ShortcutCatalog(collections: enabled, defaults: preferences.persistenceDefaults)
        if let hint = sequenceHints.visible {
            presentHint(hint, refreshLabels: true)
        }
        return enabled
    }

    // MARK: - Background Precompute

    static let precomputeLayers = ["nav", "launcher"]

    // showForLayer, resolveHoldLabels, precomputeNavLayer → ContextHUDController+ShowForLayer.swift
    // showWindow, dismiss, createWindow, positionWindow → ContextHUDController+Window.swift
    // buildLauncherKeyMap, preloadLauncherIcons → ContextHUDController+Window.swift
    // startBacktickMonitor, handleBacktickCandidate, showKindaVimCheatSheet → ContextHUDController+Window.swift
    // installCheatSheetDismissMonitors, dismissCheatSheet → ContextHUDController+Window.swift

    private func refreshKindaVimPackInstalled() async {
        let installed = await InstalledPackTracker.shared
            .isInstalled(packID: PackRegistry.kindaVim.id)
        await MainActor.run { self.kindaVimPackInstalled = installed }
    }
}
