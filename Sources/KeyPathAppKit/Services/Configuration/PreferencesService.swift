import Foundation
import KeyPathCore
import KeyPathRulesCore
import Observation

/// Key label display style for modifier and action keys on the keyboard visualization.
/// Controls whether keys like Delete, Tab, Caps Lock, Shift, Return show symbols or text.
public enum KeyLabelStyle: String, CaseIterable, Sendable {
    /// Words on the US English MacBook, which prints them. Elsewhere, each key as its keyboard prints it.
    case automatic
    /// Unicode symbols: ⌫ ⇥ ⇪ ⇧ ↩ (matches 2026+ MacBooks and international keyboards)
    case symbols
    /// Text labels: delete, tab, caps lock, shift, return (matches pre-2026 US keyboards)
    case text

    public var displayName: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .symbols: String(localized: "Symbols")
        case .text: String(localized: "Text")
        }
    }

    public var description: String {
        switch self {
        case .automatic: String(localized: "Matches your keyboard")
        case .symbols: String(localized: "⌫ ⇥ ⇪ ⇧ ↩ — matches 2026+ MacBooks")
        case .text: String(localized: "delete tab caps shift return — classic US style")
        }
    }
}

/// How the keyboard overlay renders keys that have NO mapping on a non-base
/// layer (e.g. the unmapped letters while the Nav layer is active).
public enum UnmappedLayerKeyStyle: String, CaseIterable, Sendable {
    /// Render unmapped keys exactly like the base layer — full labels, shifted
    /// symbols, normal keycap colors. Mapped keys still show their mapping.
    case baseLayer
    /// Dim unmapped keys to a dark keycap with a plain single label, so the
    /// layer's actual mappings stand out.
    case dimmed
    /// Prototype: the base-layer look at reduced strength.
    case faded
    /// Prototype: no fill, a thin outline and a quiet label.
    case outlined
    /// Prototype: a dark keycap with nothing on it.
    case blank

    /// The looks offered in Settings. The rest are prototypes, chosen in the
    /// overlay comparison window or with `keypath-cli settings`.
    public static let shipped: [UnmappedLayerKeyStyle] = [.baseLayer, .dimmed]

    /// Whether an unused key keeps its base-layer legends.
    public var keepsBaseLook: Bool {
        self == .baseLayer || self == .faded
    }

    public var displayName: String {
        switch self {
        case .baseLayer: String(localized: "Base layer")
        case .dimmed: String(localized: "Dimmed")
        case .faded: String(localized: "Faded")
        case .outlined: String(localized: "Outlined")
        case .blank: String(localized: "Blank")
        }
    }

    public var description: String {
        switch self {
        case .baseLayer: String(localized: "Unmapped keys look like the base layer")
        case .dimmed: String(localized: "Unmapped keys dim so mappings stand out")
        case .faded: String(localized: "Unmapped keys keep their legends, faded")
        case .outlined: String(localized: "Unmapped keys become outlines")
        case .blank: String(localized: "Unmapped keys show nothing")
        }
    }
}

/// Prototype: how a mapped key on a layer is labeled.
public enum LayerKeyLabelStyle: String, CaseIterable, Sendable {
    /// Each kind of mapping has its own layout.
    case today
    /// One thing in the center (a symbol, an icon or a word) and the key's own
    /// letter in the corner, always at the same strength.
    case cornerLetter
    /// As above, but a key that opens another layer shows that layer's icon
    /// from the layer picker instead of its name, and words keep two lines.
    case layerIcon

    public var displayName: String {
        switch self {
        case .today: String(localized: "Today")
        case .cornerLetter: String(localized: "Letter in every corner")
        case .layerIcon: String(localized: "Layer icon and letter")
        }
    }
}

/// What appears while a layer is active: the keyboard overlay, the shortcut list, both, or nothing.
enum ContextHUDDisplayMode: String, CaseIterable {
    case overlayOnly
    case hudOnly
    case both
    case none

    var showsKeyboard: Bool {
        self == .overlayOnly || self == .both
    }

    var showsShortcutList: Bool {
        self == .hudOnly || self == .both
    }

    var displayName: String {
        switch self {
        case .overlayOnly: String(localized: "Keyboard")
        case .hudOnly: String(localized: "Shortcut List")
        case .both: String(localized: "Both")
        case .none: String(localized: "Off")
        }
    }
}

/// Presentation timing only. Leader activation and Kanata's sequence timeout
/// are independent and never depend on a window or a display preference.
enum HintDelay: Int, CaseIterable {
    case immediate = 0
    case short = 150
    case standard = 220
    case long = 350
    case extraLong = 500

    var displayName: String {
        self == .immediate ? String(localized: "Immediately") : String(localized: "\(rawValue) ms")
    }
}

public extension ContextHUDTriggerMode {
    var description: String {
        switch self {
        case .holdToShow: String(localized: "Release the Leader key to leave Navigation.")
        case .tapToToggle: String(localized: "Release the Leader key, then press one key in Navigation.")
        }
    }

    var displayName: String {
        switch self {
        case .holdToShow: String(localized: "While I hold it")
        case .tapToToggle: String(localized: "For one key")
        }
    }
}

public extension ContextHUDHoldDelayPreset {
    var displayName: String {
        switch self {
        case .short: String(localized: "Short")
        case .medium: String(localized: "Medium")
        case .long: String(localized: "Long")
        case .custom: String(localized: "Custom")
        }
    }
}

/// Controls how KindaVim content is presented in the leader-hold shortcut list.
public enum KindaVimLeaderHUDMode: String, CaseIterable, Sendable {
    case contextualCoach
    case cheatSheetOnly
    case off

    public var displayName: String {
        switch self {
        case .contextualCoach: String(localized: "Contextual Coach + Cheatsheet")
        case .cheatSheetOnly: String(localized: "Cheatsheet Only")
        case .off: String(localized: "Use Standard Key List")
        }
    }

    public var description: String {
        switch self {
        case .contextualCoach:
            String(localized: "Mode-aware tips plus a compact command reference.")
        case .cheatSheetOnly:
            String(localized: "Show quick command reference without coaching tips.")
        case .off:
            String(localized: "Use the regular layer key list for leader hold.")
        }
    }
}

/// Manages KeyPath application preferences and settings
/// Observable values and their persistence updates share the UI's actor owner.
/// Thread-safe UserDefaults alone does not protect the stored Swift properties.
@MainActor
@Observable
final class PreferencesService: Sendable {
    // MARK: - Shared instance (backward compatible)

    static let shared = PreferencesService()

    nonisolated static let leaderKeyPreferenceKey = RecoverableRuleWrite.PreferenceRole.leader.key
    private let defaults: UserDefaults
    private let leaderDefaults: UserDefaults
    private let notificationCenter: NotificationCenter
    var persistenceDefaults: UserDefaults {
        leaderDefaults
    }

    private var suppressLeaderPersistence = false
    private var suppressShortcutListPersistence = false

    /// Whether user notifications are enabled
    var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled)
            AppLogger.shared.log("🔔 [PreferencesService] Notifications enabled: \(notificationsEnabled)")
        }
    }

    /// When true, enable comprehensive trace logging in Kanata (--trace flag)
    /// Logs every key event with timing information for debugging performance issues
    var verboseKanataLogging: Bool {
        didSet {
            defaults.set(verboseKanataLogging, forKey: Keys.verboseKanataLogging)
            AppLogger.shared.log("📊 [Preferences] verboseKanataLogging = \(verboseKanataLogging)")
            // Post notification so RuntimeCoordinator can restart with new flags
            notificationCenter.post(name: .verboseLoggingChanged, object: nil)
        }
    }

    // MARK: - Testing

    /// When true, makes the overlay window discoverable by automation tools (Peekaboo).
    /// Toggling posts a notification so the overlay controller can recreate its window with the new style.
    var accessibilityTestMode: Bool {
        didSet {
            defaults.set(accessibilityTestMode, forKey: Keys.accessibilityTestMode)
            AppLogger.shared.log("🧪 [Preferences] accessibilityTestMode = \(accessibilityTestMode)")
            notificationCenter.post(name: .accessibilityTestModeChanged, object: nil)
        }
    }

    // MARK: - Key Label Style

    /// Whether modifier/action keys show symbols (⌫ ⇥ ⇪ ⇧ ↩) or text (delete tab caps shift return)
    var keyLabelStyle: KeyLabelStyle {
        didSet {
            defaults.set(keyLabelStyle.rawValue, forKey: Keys.keyLabelStyle)
            AppLogger.shared.log("🎨 [Preferences] keyLabelStyle = \(keyLabelStyle.rawValue)")
        }
    }

    /// How unmapped keys render on non-base layers (base-layer style vs dimmed).
    var unmappedLayerKeyStyle: UnmappedLayerKeyStyle {
        didSet {
            defaults.set(unmappedLayerKeyStyle.rawValue, forKey: Keys.unmappedLayerKeyStyle)
            AppLogger.shared.log("🎨 [Preferences] unmappedLayerKeyStyle = \(unmappedLayerKeyStyle.rawValue)")
        }
    }

    /// Prototype: how mapped keys on a layer are labeled.
    var layerKeyLabelStyle: LayerKeyLabelStyle {
        didSet {
            defaults.set(layerKeyLabelStyle.rawValue, forKey: Keys.layerKeyLabelStyle)
            AppLogger.shared.log("🎨 [Preferences] layerKeyLabelStyle = \(layerKeyLabelStyle.rawValue)")
        }
    }

    /// How opaque the keyboard overlay is at rest (0.3–1.0), so it can sit over work.
    var overlayOpacity: Double {
        didSet {
            let clamped = Self.clampedOverlayOpacity(overlayOpacity)
            if clamped != overlayOpacity {
                overlayOpacity = clamped
            } else {
                defaults.set(overlayOpacity, forKey: Keys.overlayOpacity)
            }
        }
    }

    var overlayHidesActionLegends: Bool {
        didSet {
            defaults.set(overlayHidesActionLegends, forKey: Keys.overlayHidesActionLegends)
        }
    }

    /// Whether the overlay fades out after a while without typing.
    var overlayFadesWhenIdle: Bool {
        didSet {
            defaults.set(overlayFadesWhenIdle, forKey: Keys.overlayFadesWhenIdle)
            AppLogger.shared.log("🎨 [Preferences] overlayFadesWhenIdle = \(overlayFadesWhenIdle)")
        }
    }

    nonisolated static func clampedOverlayOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.3), 1.0)
    }

    // MARK: - Leader Key Configuration

    /// Primary leader key preference (Space → Nav by default)
    /// This is independent of any collection - collections just target this layer
    var leaderKeyPreference: LeaderKeyPreference {
        didSet {
            guard !suppressLeaderPersistence else { return }
            if let data = try? JSONEncoder().encode(leaderKeyPreference) {
                leaderDefaults.set(data, forKey: Keys.leaderKeyPreference)
                AppLogger.shared.log("🎯 [Preferences] Leader key: \(leaderKeyPreference.key) → \(leaderKeyPreference.targetLayer.displayName) (enabled: \(leaderKeyPreference.enabled))")
            }
        }
    }

    /// Update the generation candidate without creating a crash window before
    /// ConfigurationService has durably journaled the preference transaction.
    func stageLeaderKeyPreference(_ preference: LeaderKeyPreference) {
        suppressLeaderPersistence = true
        leaderKeyPreference = preference
        suppressLeaderPersistence = false
    }

    func reloadLeaderKeyPreference(from defaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.canonical) {
        stageLeaderKeyPreference(
            LeaderKeyPreference(persistedData: defaults.data(forKey: Self.leaderKeyPreferenceKey))
        )
    }

    // MARK: - Education Hints

    /// How many times the "Overlay Hidden" education message has been shown
    var overlayHiddenHintShowCount: Int {
        didSet {
            defaults.set(overlayHiddenHintShowCount, forKey: Keys.overlayHiddenHintShowCount)
        }
    }

    // MARK: - App-Scoped Suppression

    /// Bundle identifiers of apps where the live keyboard overlay AND the
    /// context HUD hint panel should auto-hide while that app is frontmost.
    /// Restored when focus moves to any other app.
    ///
    /// Ships with Figma by default — its hold-to-pan keyboard interactions
    /// conflict with the overlay's hold-Space activation.
    var overlaySuppressedBundleIDs: Set<String> {
        didSet {
            defaults.set(
                Array(overlaySuppressedBundleIDs).sorted(),
                forKey: Keys.overlaySuppressedBundleIDs
            )
            notificationCenter.post(
                name: .overlaySuppressedBundleIDsChanged,
                object: nil
            )
        }
    }

    // MARK: - Context HUD Configuration

    /// Keeps the password field badge coming back after its first few appearances.
    var alwaysShowSecureInputBadge: Bool {
        didSet { defaults.set(alwaysShowSecureInputBadge, forKey: Keys.alwaysShowSecureInputBadge) }
    }

    var secureInputBadgeCount: Int {
        didSet { defaults.set(secureInputBadgeCount, forKey: Keys.secureInputBadgeCount) }
    }

    var showSequenceHints: Bool {
        didSet { defaults.set(showSequenceHints, forKey: Keys.showSequenceHints) }
    }

    var hintDelay: HintDelay {
        didSet { defaults.set(hintDelay.rawValue, forKey: Keys.hintDelay) }
    }

    // Temporary app exclusions also disarm the engine's browsing controls.
    var hintsSuppressedForApp = false
    var sequenceHintsEnabled: Bool {
        showSequenceHints && !hintsSuppressedForApp
    }

    /// The automatic display for an active layer. Manual opens stay independent.
    var contextHUDDisplayMode: ContextHUDDisplayMode {
        didSet {
            defaults.set(contextHUDDisplayMode.rawValue, forKey: Keys.contextHUDDisplayMode)
            AppLogger.shared.log("🎯 [Preferences] contextHUDDisplayMode = \(contextHUDDisplayMode.rawValue)")
        }
    }

    /// How long the Navigation layer remains active after the Leader activates.
    var contextHUDTriggerMode: ContextHUDTriggerMode {
        didSet {
            guard !suppressShortcutListPersistence else { return }
            leaderDefaults.set(contextHUDTriggerMode.rawValue, forKey: Keys.contextHUDTriggerMode)
            AppLogger.shared.log("🎯 [Preferences] contextHUDTriggerMode = \(contextHUDTriggerMode.rawValue)")
        }
    }

    /// Leader key hold duration for activating Navigation.
    var contextHUDHoldDelayPreset: ContextHUDHoldDelayPreset {
        didSet {
            guard !suppressShortcutListPersistence else { return }
            leaderDefaults.set(contextHUDHoldDelayPreset.rawValue, forKey: Keys.contextHUDHoldDelayPreset)
            AppLogger.shared.log("🎯 [Preferences] contextHUDHoldDelayPreset = \(contextHUDHoldDelayPreset.rawValue)")
        }
    }

    /// Custom hold duration in milliseconds (used when preset is `.custom`).
    var contextHUDHoldDelayCustomMs: Int {
        didSet {
            guard !suppressShortcutListPersistence else { return }
            let clamped = Self.clampedContextHUDHoldDelayCustomMs(contextHUDHoldDelayCustomMs)
            if clamped != contextHUDHoldDelayCustomMs {
                contextHUDHoldDelayCustomMs = clamped
            } else {
                leaderDefaults.set(contextHUDHoldDelayCustomMs, forKey: Keys.contextHUDHoldDelayCustomMs)
                AppLogger.shared.log("🎯 [Preferences] contextHUDHoldDelayCustomMs = \(contextHUDHoldDelayCustomMs)")
            }
        }
    }

    nonisolated static let contextHUDHoldDelayRange = 100 ... 2000

    /// Effective hold duration in milliseconds used by generated config.
    var contextHUDHoldDelayMs: Int {
        contextHUDHoldDelayPreset.milliseconds ?? contextHUDHoldDelayCustomMs
    }

    func navigationMode(in collections: [RuleCollection], leader: LeaderKeyPreference? = nil) -> ContextHUDTriggerMode {
        let leader = leader ?? leaderKeyPreference
        return leader.navigationMode(contextHUDTriggerMode, sequences: SequencesConfig.active(in: collections, leader: leader))
    }

    var shortcutListGenerationInput: ShortcutListGenerationInput {
        ShortcutListGenerationInput(
            triggerMode: contextHUDTriggerMode,
            holdDelayPreset: contextHUDHoldDelayPreset,
            customHoldDelayMs: contextHUDHoldDelayCustomMs
        )
    }

    /// Reload only the configuration-affecting shortcut-list values after their
    /// retained write settles. This intentionally avoids emitting the legacy
    /// notification-driven regeneration path.
    func reloadShortcutListGenerationInput(from defaults: UserDefaults? = nil) {
        let input = ShortcutListGenerationInput(persistedIn: defaults ?? leaderDefaults)
        stageShortcutListGenerationInput(ShortcutListGenerationInput(
            triggerMode: input.triggerMode,
            holdDelayPreset: input.holdDelayPreset,
            customHoldDelayMs: Self.clampedContextHUDHoldDelayCustomMs(input.customHoldDelayMs)
        ))
    }

    func stageShortcutListGenerationInput(_ input: ShortcutListGenerationInput) {
        suppressShortcutListPersistence = true
        contextHUDTriggerMode = input.triggerMode
        contextHUDHoldDelayPreset = input.holdDelayPreset
        contextHUDHoldDelayCustomMs = input.customHoldDelayMs
        suppressShortcutListPersistence = false
    }

    /// Selected educational Neovim topics shown in leader-hold quick reference.
    /// Stores raw values from `NeovimTerminalCategory`.
    var neovimReferenceTopics: Set<String> {
        didSet {
            let effective = neovimReferenceTopics.isEmpty ? Defaults.neovimReferenceTopics : neovimReferenceTopics
            if effective != neovimReferenceTopics {
                neovimReferenceTopics = effective
                return
            }
            defaults.set(Array(effective).sorted(), forKey: Keys.neovimReferenceTopics)
            AppLogger.shared.log(
                "🎯 [Preferences] neovimReferenceTopics = \(Array(effective).sorted().joined(separator: ","))"
            )
        }
    }

    // MARK: - Keys

    private enum Keys {
        static let notificationsEnabled = "KeyPath.Notifications.Enabled"
        static let verboseKanataLogging = "KeyPath.Diagnostics.VerboseKanataLogging"
        static let accessibilityTestMode = "KeyPath.Testing.AccessibilityTestMode"
        static let leaderKeyPreference = PreferencesService.leaderKeyPreferenceKey
        static let contextHUDDisplayMode = "KeyPath.ContextHUD.DisplayMode"
        static let contextHUDTriggerMode = RecoverableRuleWrite.PreferenceRole.contextHUDTriggerMode.key
        static let contextHUDHoldDelayPreset = RecoverableRuleWrite.PreferenceRole.contextHUDHoldDelayPreset.key
        static let contextHUDHoldDelayCustomMs = RecoverableRuleWrite.PreferenceRole.contextHUDHoldDelayCustomMs.key
        static let neovimReferenceTopics = "KeyPath.Neovim.ReferenceTopics"
        static let neovimReferenceTopicsVersion = "KeyPath.Neovim.ReferenceTopicsVersion"
        static let keyLabelStyle = "KeyPath.Display.KeyLabelStyle"
        static let unmappedLayerKeyStyle = "KeyPath.Overlay.UnmappedLayerKeyStyle"
        static let layerKeyLabelStyle = "KeyPath.Overlay.LayerKeyLabelStyle"
        static let overlayOpacity = "KeyPath.Overlay.Opacity"
        static let overlayHidesActionLegends = "KeyPath.Overlay.HidesActionLegends"
        static let overlayFadesWhenIdle = "KeyPath.Overlay.FadesWhenIdle"
        static let showSequenceHints = "KeyPath.Hints.ShowSequences"
        static let alwaysShowSecureInputBadge = "KeyPath.SecureInput.AlwaysShowBadge"
        static let secureInputBadgeCount = "KeyPath.SecureInput.BadgeCount"
        static let hintDelay = "KeyPath.Hints.DelayMs"
        static let overlayHiddenHintShowCount = "KeyPath.Education.OverlayHiddenHintShowCount"
        static let overlaySuppressedBundleIDs = "KeyPath.Overlay.SuppressedBundleIDs"
    }

    // MARK: - Defaults

    private enum Defaults {
        static let notificationsEnabled = true
        #if DEBUG
            static let verboseKanataLogging = true // Debug builds favor diagnostics
        #else
            static let verboseKanataLogging = false // Release builds favor smaller logs
        #endif
        static let keyLabelStyle = KeyLabelStyle.automatic
        static let unmappedLayerKeyStyle = UnmappedLayerKeyStyle.baseLayer
        static let overlayOpacity = 1.0
        static let overlayFadesWhenIdle = true
        static let accessibilityTestMode = false
        // Nothing pops up on a layer hold unless the user picks it: holding Space to
        // type must not flash a window for people who never asked for one.
        static let contextHUDDisplayMode = ContextHUDDisplayMode.none
        static let contextHUDTriggerMode = ShortcutListGenerationInput.defaultTriggerMode
        static let contextHUDHoldDelayPreset = ShortcutListGenerationInput.defaultHoldDelayPreset
        static let contextHUDHoldDelayCustomMs = ShortcutListGenerationInput.defaultCustomHoldDelayMs
        static let neovimReferenceTopics = NeovimTerminalCategory.defaultRawValues
        static let neovimReferenceTopicsVersion = 2
        /// Figma uses hold-Space for pan/navigate; the overlay's hold-Space
        /// leader interferes. Ship disabled there by default — user can
        /// add more apps in Settings → On Screen → More….
        static let overlaySuppressedBundleIDs: Set<String> = [
            "com.figma.Desktop",
            "com.figma.agent"
        ]
    }

    // MARK: - Initialization

    init(
        leaderDefaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.canonical,
        defaults: UserDefaults = RecoverableRuleWrite.PreferenceDefaults.applicationDefaults,
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaults = defaults
        self.leaderDefaults = leaderDefaults
        self.notificationCenter = notificationCenter
        // The command-action feature was removed in #879. Clear its retired
        // preference so older installs do not retain a misleading security flag.
        defaults.removeObject(forKey: "KeyPath.Security.ConfigCommandActionsEnabled")

        // Load stored preferences or use defaults

        notificationsEnabled =
            defaults.object(forKey: Keys.notificationsEnabled) as? Bool
                ?? Defaults.notificationsEnabled

        verboseKanataLogging =
            defaults.object(forKey: Keys.verboseKanataLogging) as? Bool
                ?? Defaults.verboseKanataLogging

        // Key label style
        let keyLabelStyleString = defaults.string(forKey: Keys.keyLabelStyle)
            ?? Defaults.keyLabelStyle.rawValue
        keyLabelStyle = KeyLabelStyle(rawValue: keyLabelStyleString) ?? Defaults.keyLabelStyle

        // Unmapped-key rendering on non-base layers
        let unmappedLayerKeyStyleString = defaults.string(forKey: Keys.unmappedLayerKeyStyle)
            ?? Defaults.unmappedLayerKeyStyle.rawValue
        unmappedLayerKeyStyle = UnmappedLayerKeyStyle(rawValue: unmappedLayerKeyStyleString) ?? Defaults.unmappedLayerKeyStyle
        layerKeyLabelStyle = defaults.string(forKey: Keys.layerKeyLabelStyle)
            .flatMap(LayerKeyLabelStyle.init(rawValue:)) ?? .today
        overlayOpacity = Self.clampedOverlayOpacity(
            defaults.object(forKey: Keys.overlayOpacity) as? Double ?? Defaults.overlayOpacity
        )
        overlayHidesActionLegends = defaults.bool(forKey: Keys.overlayHidesActionLegends)
        overlayFadesWhenIdle = defaults.object(forKey: Keys.overlayFadesWhenIdle) as? Bool
            ?? Defaults.overlayFadesWhenIdle
        alwaysShowSecureInputBadge = defaults.bool(forKey: Keys.alwaysShowSecureInputBadge)
        secureInputBadgeCount = max(0, defaults.integer(forKey: Keys.secureInputBadgeCount))
        showSequenceHints = defaults.object(forKey: Keys.showSequenceHints) as? Bool ?? true
        hintDelay = (defaults.object(forKey: Keys.hintDelay) as? Int).flatMap(HintDelay.init(rawValue:)) ?? .standard

        // Testing preferences
        accessibilityTestMode =
            defaults.object(forKey: Keys.accessibilityTestMode) as? Bool
                ?? Defaults.accessibilityTestMode

        // Leader key preference
        leaderKeyPreference = LeaderKeyPreference(
            persistedData: leaderDefaults.data(forKey: Keys.leaderKeyPreference)
        )

        // Education hints
        overlayHiddenHintShowCount =
            defaults.object(forKey: Keys.overlayHiddenHintShowCount) as? Int ?? 0

        // App-scoped overlay suppression list. UserDefaults stores an Array;
        // decode to Set, fall back to the Figma-seeded default if unset.
        if let stored = defaults.stringArray(forKey: Keys.overlaySuppressedBundleIDs) {
            overlaySuppressedBundleIDs = Set(stored)
        } else {
            overlaySuppressedBundleIDs = Defaults.overlaySuppressedBundleIDs
        }

        // Context HUD preferences
        let hudModeString = defaults.string(forKey: Keys.contextHUDDisplayMode)
            ?? Defaults.contextHUDDisplayMode.rawValue
        contextHUDDisplayMode = ContextHUDDisplayMode(rawValue: hudModeString)
            ?? Defaults.contextHUDDisplayMode

        let triggerModeString = leaderDefaults.string(forKey: Keys.contextHUDTriggerMode)
            ?? Defaults.contextHUDTriggerMode.rawValue
        contextHUDTriggerMode = ContextHUDTriggerMode(rawValue: triggerModeString)
            ?? Defaults.contextHUDTriggerMode

        let holdDelayPresetString = leaderDefaults.string(forKey: Keys.contextHUDHoldDelayPreset)
            ?? Defaults.contextHUDHoldDelayPreset.rawValue
        contextHUDHoldDelayPreset = ContextHUDHoldDelayPreset(rawValue: holdDelayPresetString)
            ?? Defaults.contextHUDHoldDelayPreset

        let storedCustomDelay = leaderDefaults.object(forKey: Keys.contextHUDHoldDelayCustomMs) as? Int
        let rawCustomDelay = storedCustomDelay ?? Defaults.contextHUDHoldDelayCustomMs
        let sanitizedCustomDelay = Self.clampedContextHUDHoldDelayCustomMs(rawCustomDelay)
        contextHUDHoldDelayCustomMs = sanitizedCustomDelay
        if storedCustomDelay != nil, sanitizedCustomDelay != rawCustomDelay {
            leaderDefaults.set(sanitizedCustomDelay, forKey: Keys.contextHUDHoldDelayCustomMs)
        }

        let storedNeovimTopics = Set(defaults.stringArray(forKey: Keys.neovimReferenceTopics) ?? [])
        let validNeovimTopics = Set(NeovimTerminalCategory.allCases.map(\.rawValue))
        let sanitizedNeovimTopics = storedNeovimTopics.intersection(validNeovimTopics)
        let topicsVersion = defaults.object(forKey: Keys.neovimReferenceTopicsVersion) as? Int ?? 0
        let legacyDefault = Set([NeovimTerminalCategory.basicMotions.rawValue])
        let migratedNeovimTopics: Set<String> = if topicsVersion < Defaults.neovimReferenceTopicsVersion, sanitizedNeovimTopics == legacyDefault {
            Defaults.neovimReferenceTopics
        } else {
            sanitizedNeovimTopics
        }
        neovimReferenceTopics = migratedNeovimTopics.isEmpty
            ? Defaults.neovimReferenceTopics
            : migratedNeovimTopics
        defaults.set(Defaults.neovimReferenceTopicsVersion, forKey: Keys.neovimReferenceTopicsVersion)

        AppLogger.shared.log(
            "🔧 [PreferencesService] Initialized - Verbose logging: \(verboseKanataLogging)"
        )
    }
}

private extension PreferencesService {
    nonisolated static func clampedContextHUDHoldDelayCustomMs(_ delay: Int) -> Int {
        min(max(delay, contextHUDHoldDelayRange.lowerBound), contextHUDHoldDelayRange.upperBound)
    }
}
