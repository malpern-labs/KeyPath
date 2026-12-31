import AppKit
import Carbon
import Foundation
import KeyPathCore
import KeyPathRulesCore
import Observation
import SwiftUI

/// Unified visual state for a single key on the overlay.
/// Replaces separate collections (pressedKeyCodes, holdActiveKeyCodes,
/// holdLabels) with one map entry per key.
struct KeyVisualState: Equatable {
    var isPressed: Bool = false
    var isHoldActive: Bool = false
    var holdLabel: String?

    var appearsPressed: Bool {
        isPressed || isHoldActive
    }

    var isIdle: Bool {
        !isPressed && !isHoldActive && holdLabel == nil
    }
}

/// The state of one key, watched by that key's view alone.
@MainActor
@Observable
final class LiveKeyState {
    fileprivate(set) var value: KeyVisualState

    init(_ value: KeyVisualState = .init()) {
        self.value = value
    }
}

@MainActor
@Observable
final class LiveKeyStates {
    @ObservationIgnored private var keys: [UInt16: LiveKeyState] = [:]
    @ObservationIgnored private var states: [UInt16: KeyVisualState] = [:]
    /// Goes up when any key changes, for the few things that follow all of them.
    private(set) var changeCount = 0

    subscript(keyCode: UInt16) -> LiveKeyState {
        if let key = keys[keyCode] { return key }
        let key = LiveKeyState(states[keyCode] ?? .init())
        keys[keyCode] = key
        return key
    }

    func update(from newStates: [UInt16: KeyVisualState]) {
        guard newStates != states else { return }
        states = newStates
        changeCount += 1
        for (keyCode, key) in keys {
            let value = newStates[keyCode] ?? .init()
            if key.value != value { key.value = value }
        }
    }
}

/// ViewModel for keyboard visualization that tracks pressed keys
@MainActor
@Observable
class KeyboardVisualizationViewModel {
    // MARK: - Key State

    /// Unified per-key visual state map (source of truth for press/hold/fade state)
    /// The keyboard must not read this while drawing: every press changes it, and
    /// would redraw every key. It reads `liveKeys` instead.
    var keyVisualStates: [UInt16: KeyVisualState] = [:] {
        didSet { liveKeys.update(from: keyVisualStates) }
    }

    /// The same states, one object per key, so a press redraws one key.
    @ObservationIgnored let liveKeys = LiveKeyStates()

    var layout: PhysicalLayout = .macBookUS
    /// Fade level for outline state (0 = fully visible, 1 = outline-only faded)
    var fadeAmount: CGFloat = 0
    /// Deep fade level for full keyboard opacity (0 = normal, 1 = 5% visible)
    var deepFadeAmount: CGFloat = 0

    // MARK: - Computed Accessors (backward compatibility)

    var pressedKeyCodes: Set<UInt16> {
        Set(keyVisualStates.filter(\.value.isPressed).map(\.key))
    }

    var holdActiveKeyCodes: Set<UInt16> {
        Set(keyVisualStates.filter(\.value.isHoldActive).map(\.key))
    }

    var holdLabels: [UInt16: String] {
        keyVisualStates.compactMapValues(\.holdLabel)
    }

    // MARK: - Layer State

    /// Current Kanata layer name (e.g., "base", "nav", "symbols")
    var currentLayerName: String = "base"
    var editingLayerName: String?
    var liveLayerName = "base"
    /// KeyPath itself switched to the live layer, so its unused keys don't reach Base.
    var isOnSwitchedLayer = false {
        didSet { redrawIfSwitchChanged() }
    }

    /// Whether the keys were last drawn for a layer KeyPath switched to.
    @ObservationIgnored var drawnAsSwitched = false

    /// Whether the layer key mapping is being built (for loading indicator)
    var isLoadingLayerMap: Bool = false
    /// Key code of the currently selected key in the mapper drawer (nil when no selection)
    /// Used to show a visual highlight on the key being edited
    var selectedKeyCode: UInt16?
    private(set) var appliedRemapKeyCode: UInt16?
    private(set) var appliedRemapLayer: String?
    private var appliedRemapTask: Task<Void, Never>?

    func highlightAppliedRemap(keyCode: UInt16, layer: String) {
        appliedRemapTask?.cancel()
        appliedRemapKeyCode = keyCode
        appliedRemapLayer = layer
        appliedRemapTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.appliedRemapKeyCode = nil
            self?.appliedRemapLayer = nil
        }
    }

    /// Key code being hovered in rules/launcher tabs (for secondary highlight)
    var hoveredRuleKeyCode: UInt16?
    /// Keys lit for a moment because their pack was just turned on.
    var packLitKeyCodes: Set<UInt16> = []
    @ObservationIgnored var knownEnabledPackIDs: Set<UUID>?
    @ObservationIgnored var packKeyCodesWaiting: Set<UInt16> = []
    @ObservationIgnored var packGlowTask: Task<Void, Never>?
    /// Key mapping for the current layer: keyCode -> LayerKeyInfo
    var layerKeyMap: [UInt16: LayerKeyInfo] = [:]
    /// Idle labels for tap-hold inputs (show tap output when not pressed)
    var tapHoldIdleLabels: [UInt16: String] = [:]
    /// Custom icons for keys set via push-msg (keyCode -> icon name)
    /// Example: "arrow-left", "safari", "home"
    var customIcons: [UInt16: String] = [:]
    /// Most recently pressed key (for icon association)
    @ObservationIgnored var lastPressedKeyCode: UInt16?
    /// Icon clear tasks (keyCode -> task that clears the icon)
    @ObservationIgnored var iconClearTasks: [UInt16: Task<Void, Never>] = [:]
    /// Keys emphasized via push-msg emphasis command
    /// Example: (push-msg "emphasis:h,j,k,l") sets HJKL as emphasized
    var customEmphasisKeyCodes: Set<UInt16> = []

    // MARK: - Layer Preview (System Pack Activators)

    /// Key codes that trigger a layer preview on hold (e.g., F/J for Vallack nav, Caps Lock for hyper layer)
    var layerPreviewActivators: Set<UInt16> = []
    /// Per-key target layers: keyCode -> layer name to preview when that key is held
    var layerPreviewTargets: [UInt16: String] = [:]
    /// Delayed task for activating the layer preview
    @ObservationIgnored var layerPreviewTask: Task<Void, Never>?
    /// Whether we're currently showing a layer preview (not a real kanata layer change)
    @ObservationIgnored var isShowingLayerPreview: Bool = false

    // MARK: - Launcher Mode State

    /// Launcher mappings for overlay display (key -> LauncherMapping)
    var launcherMappings: [String: LauncherMapping] = [:]
    /// Pre-computed launcher mappings cache, ready before layer switch
    @ObservationIgnored var cachedLauncherMappings: [String: LauncherMapping]?
    /// Pre-built layer mappings from startup prebuild, keyed by layer name.
    /// Used for instant layer switching without waiting for async simulator.
    @ObservationIgnored var prebuiltLayerMappings: [String: [UInt16: LayerKeyInfo]] = [:]
    /// Bumped by invalidateLayerMappings so a prebuild started earlier cannot
    /// install labels built from the old rules after the cache was cleared.
    @ObservationIgnored var prebuildGeneration = 0
    @ObservationIgnored var prebuildTask: Task<Void, Never>?

    // MARK: - Optional Feature Collections

    /// Whether the Typing Sounds collection is enabled
    var isTypingSoundsEnabled: Bool = false

    // MARK: - TCP Connection State

    /// Whether Kanata TCP server is responding (based on receiving events)
    /// When false, overlay shows "not connected" indicator
    var isKanataConnected: Bool = false

    /// Last time we received any TCP event (for connection timeout detection)
    @ObservationIgnored var lastTcpEventTime: Date?

    /// The engine run whose keys are shown, by its control socket
    @ObservationIgnored var lastEngine: String?

    /// How long without events before we consider disconnected (seconds)
    @ObservationIgnored let tcpConnectionTimeout: TimeInterval = KeyPathConstants.Timing.tcpConnectionTimeout

    // MARK: - One-Shot Modifier State

    /// Active one-shot modifiers (modifier key names like "lsft", "lctl")
    /// Cleared on next key press after activation
    var activeOneShotModifiers: Set<String> = []

    /// Caps Word is on in the engine (#1658).
    var isCapsWordActive = false

    /// Tracks keys currently undergoing async hold-label resolution to avoid duplicate simulator runs
    @ObservationIgnored var resolvingHoldLabels: Set<UInt16> = []
    /// Short-lived cache of resolved hold labels to avoid repeated simulator runs (keyCode -> (label, timestamp))
    @ObservationIgnored var holdLabelCache: [UInt16: (label: String, timestamp: Date)] = [:]
    /// Cache time-to-live in seconds
    @ObservationIgnored let holdLabelCacheTTL: TimeInterval = KeyPathConstants.Timing.holdLabelCacheTTL
    /// Pending delayed clears for hold-active keys to tolerate tap-hold-press jitter
    @ObservationIgnored var holdClearWorkItems: [UInt16: DispatchWorkItem] = [:]

    // MARK: - Tap-Hold Output Suppression

    /// Dynamically tracks tap-hold source keys to their tap output keys.
    /// Populated when TapActivated events are received from Kanata.
    /// Example: capslock (57) -> esc (53) when TapActivated says key=caps, action=esc
    @ObservationIgnored var dynamicTapHoldOutputMap: [UInt16: Set<UInt16>] = [:]

    /// Output keyCodes that should be temporarily suppressed due to recent tap activation.
    /// Populated when TapActivated fires (since the source key may already be released).
    /// Auto-cleared after a brief delay.
    @ObservationIgnored var recentTapOutputs: Set<UInt16> = []

    /// Pending tasks to clear tap outputs from temporary suppression
    @ObservationIgnored var tapOutputClearTasks: [UInt16: Task<Void, Never>] = [:]

    /// Source keys that are currently pressed (for output suppression).
    /// While a source key is in this set, its mapped output keys won't be added to pressedKeyCodes.
    @ObservationIgnored var activeTapHoldSources: Set<UInt16> = []

    // MARK: - Remap Output Suppression

    /// Maps input keyCode -> output keyCode for simple remaps.
    /// Built from layerKeyMap when mappings change.
    /// Example: A->B mapping would have [0: 11] (keyCode 0=A maps to keyCode 11=B)
    @ObservationIgnored var remapOutputMap: [UInt16: UInt16] = [:]

    /// Recently released remap source keys kept briefly to suppress delayed outputs.
    @ObservationIgnored var recentRemapSourceKeyCodes: Set<UInt16> = []
    /// Pending tasks to clear remap sources from temporary suppression.
    @ObservationIgnored var remapSourceClearTasks: [UInt16: Task<Void, Never>] = [:]

    // MARK: - Observers

    /// Key input notification observer
    @ObservationIgnored var keyInputObserver: NotificationCenter.ObservationToken?
    /// TCP heartbeat notification observer (layer polling)
    @ObservationIgnored var tcpHeartbeatObserver: NotificationCenter.ObservationToken?
    /// Hold activated notification observer
    @ObservationIgnored var holdActivatedObserver: NotificationCenter.ObservationToken?
    /// Tap activated notification observer
    @ObservationIgnored var tapActivatedObserver: NotificationCenter.ObservationToken?
    /// Push message notification observer (for icon/emphasis messages)
    @ObservationIgnored var messagePushObserver: NotificationCenter.ObservationToken?
    /// Rule collections changed notification observer (for feature toggle updates)
    @ObservationIgnored var ruleCollectionsObserver: Any?
    /// One-shot activated notification observer
    @ObservationIgnored var oneShotObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored var capsWordObserver: NotificationCenter.ObservationToken?
    /// App context observation task (for app-specific key overrides)
    @ObservationIgnored var appContextObservationTask: Task<Void, Never>?
    /// Current app's bundle identifier for overlay updates
    @ObservationIgnored var currentAppBundleId: String?

    // MARK: - Layer Mapping

    /// Service for building layer key mappings
    @ObservationIgnored let layerKeyMapper = LayerKeyMapper.shared
    /// Task for building layer mapping
    @ObservationIgnored var layerMapTask: Task<Void, Never>?

    // MARK: - Idle Monitoring

    @ObservationIgnored var isCapturing = false
    /// Other windows that show this keyboard while the overlay is hidden (the
    /// comparison window). Capture goes on while there are any.
    @ObservationIgnored var captureHolds = 0
    @ObservationIgnored var idleMonitorTask: Task<Void, Never>?
    @ObservationIgnored var lastInteraction: Date = .init()

    @ObservationIgnored let idleTimeout: TimeInterval = 10
    @ObservationIgnored let deepFadeTimeout: TimeInterval = 48
    @ObservationIgnored let deepFadeRamp: TimeInterval = 2
    @ObservationIgnored let idlePollInterval: TimeInterval = 0.25
}
