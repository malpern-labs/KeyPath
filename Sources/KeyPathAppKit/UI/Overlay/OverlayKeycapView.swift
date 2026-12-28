import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// A read-only keycap for the live overlay.
/// Uses layout roles (based on physical properties) for structure,
/// and optical adjustments (based on label) for visual harmony.
struct OverlayKeycapView: View {
    @Environment(\.overlayAssignmentCommands) var assignmentCommands
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.overlayRedrawProbe) private var redrawProbe
    let key: PhysicalKey
    let baseLabel: String
    var isPressed: Bool
    /// Scale factor from keyboard resize (1.0 = default size)
    let scale: CGFloat
    var actionLegendCapacity = KeycapActionLegend.visibleLimit
    /// Whether dark mode is active (for backlight glow)
    var isDarkMode: Bool = false
    /// Whether caps lock is engaged (for indicator light)
    var isCapsLockOn: Bool = false
    /// Fade amount: 0 = fully visible, 1 = fully faded
    var fadeAmount: CGFloat = 0
    /// Current layer name for Touch ID key display
    var currentLayerName: String = "base"
    /// Whether layer mapping is loading (shows spinner on Touch ID key)
    var isLoadingLayerMap: Bool = false
    /// Layer-specific key info (what this key does in current layer)
    var layerKeyInfo: LayerKeyInfo?
    /// Whether this key is emphasized (highlighted with accent color for layer hints)
    var isEmphasized: Bool = false
    /// Whether this key has an active one-shot modifier (temporary highlight)
    var isOneShot: Bool = false
    /// Whether Caps Word is on and this key shows it
    var isCapsWordActive: Bool = false
    /// Hold label to display when tap-hold key is in hold state
    var holdLabel: String?
    /// Whether this key is currently in a hold-active state (for orange coloring)
    var isHoldActive: Bool = false
    /// Idle label to display for tap-hold inputs when not pressed
    var tapHoldIdleLabel: String?
    /// Callback when key is clicked (not dragged)
    var onKeyClick: ((PhysicalKey, LayerKeyInfo?) -> Void)?
    /// Callback when key is double-clicked in launcher mode (opens edit panel)
    var onKeyDoubleClick: ((PhysicalKey, LayerKeyInfo?) -> Void)?
    /// Right-click "Remap…"; works whether or not the drawer is open.
    var onKeyRemap: ((PhysicalKey, LayerKeyInfo?) -> Void)?
    /// Right-click "Reset to Default", offered only for the user's own rule on this layer.
    var onKeyReset: ((PhysicalKey) -> Void)?
    var isResettable = false
    /// GMK colorway for keycap styling
    var colorway: GMKColorway = .default
    /// Layout total width for rainbow gradient calculation (default 15 for standard keyboards)
    var layoutTotalWidth: CGFloat = 15.0
    /// Whether to hide alpha labels (used when floating labels handle animation)
    var useFloatingLabels: Bool = false
    /// Whether to show scooped/dished home row keys (Kinesis style)
    var showScoopedHomeRow: Bool = false
    /// Whether this key is selected in the mapper drawer (shows selection highlight)
    var isSelected: Bool = false
    var showsAppliedRemap = false
    /// Whether this key is being hovered in the rules/launcher list (shows secondary highlight)
    var isHoveredByRule: Bool = false
    /// Whether this key is lit for a moment because its pack was just turned on
    var isLitByPack: Bool = false
    /// Whether the inspector/drawer is visible (determines click vs drag behavior)
    var isInspectorVisible: Bool = false
    /// Custom icon name set via push-msg (e.g., "arrow-left", "safari")
    var customIcon: String?
    /// Override for shift label from system keymap (e.g., French: 1→&, not 1→!)
    var shiftLabelOverride: String?

    // MARK: - Launcher Mode

    /// Whether launcher mode is active (shows app icons on mapped keys)
    var isLauncherMode: Bool = false
    /// Launcher mapping for this key (nil = no mapping)
    var launcherMapping: LauncherMapping?
    /// Whether we're in a keymap transition window (bypasses remap gating for animation)
    var isKeymapTransitioning: Bool = false
    /// Zone color from active system pack (takes priority over collection colors)
    var zoneColor: Color?
    /// Subtitle from active system pack (e.g., "⌃" under Q for hold modifier)
    var zoneSubtitle: String?

    /// What this key shows on the current layer, worked out by the keyboard
    /// once for every key. Nil when the keycap is built on its own (previews,
    /// tests); it then works the answer out from its own inputs.
    var resolvedFace: OverlayKeyFace?

    var face: OverlayKeyFace {
        resolvedFace ?? OverlayKeyFace(
            key: key,
            baseLabel: baseLabel,
            info: layerKeyInfo,
            launcherMapping: launcherMapping,
            zoneColor: zoneColor,
            zoneSubtitle: zoneSubtitle,
            tapHoldIdleLabel: tapHoldIdleLabel,
            customIcon: customIcon,
            systemActionSymbol: systemActionIcon,
            highlight: OverlayKeyFace.Highlight(
                isCapsWordActive: isCapsWordActive, isOneShot: isOneShot, isEmphasized: isEmphasized
            ),
            showScoopedHomeRow: showScoopedHomeRow,
            context: OverlayKeyFace.Context(
                layerName: currentLayerName,
                isLauncherMode: isLauncherMode,
                unmappedStyle: services.preferences.unmappedLayerKeyStyle,
                labelStyle: services.preferences.layerKeyLabelStyle
            )
        )
    }

    /// Home Row Mods use the same visual treatment as pack subtitles: keep the
    /// alpha/punctuation key as the primary legend and show the held modifier below it.
    var rendersHomeRowModSubtitle: Bool {
        face.rendersHomeRowModSubtitle
    }

    /// Once Kanata resolves a tap-hold key into hold state, render the single
    /// resolved hold output instead of the idle alpha+modifier subtitle pair.
    var isResolvedHomeRowModHold: Bool {
        rendersHomeRowModSubtitle && isPressed && isHoldActive && holdLabel != nil
    }

    /// Whether this key has a launcher mapping
    var hasLauncherMapping: Bool {
        launcherMapping != nil
    }

    // MARK: - Layer Mode (Vim/Nav)

    /// Whether this key uses the layer style. See `OverlayKeyFace.isLayerMode`.
    var isLayerMode: Bool {
        face.isLayerMode
    }

    var isVisuallyUnmappedLayerKey: Bool {
        face.isVisuallyUnmapped
    }

    var isInlineLayer: Bool {
        face.isInlineLayer
    }

    static let inlineLayerNames = OverlayKeyFace.inlineLayerNames

    /// Whether this key has a meaningful layer mapping (not transparent/identity)
    var hasLayerMapping: Bool {
        face.hasLayerMapping
    }

    var isIdentityLayerMapping: Bool {
        face.isIdentityLayerMapping
    }

    var isNavIdentityMapping: Bool {
        face.isNavIdentityMapping
    }

    /// Size thresholds for typography adaptation
    var isSmallSize: Bool {
        scale < 0.8
    }

    var isLargeSize: Bool {
        scale >= 1.5
    }

    /// Whether this key is a home row key
    var isHomeRowKey: Bool {
        face.isHomeRowKey
    }

    /// Whether this keycap has visible content (not Color.clear)
    /// When floating labels are enabled, standard keys render Color.clear and floating labels handle the content
    var hasVisibleContent: Bool {
        // If floating labels are disabled, always render content
        guard useFloatingLabels else { return true }

        if rendersHomeRowModSubtitle {
            return true
        }

        // Special keys always render their own content
        if hasSpecialLabel {
            return true
        }

        // If there's a nav overlay symbol, render it (arrow only, letter handled by floating label)
        if navOverlaySymbol != nil {
            return true
        }

        // Nav identity mappings render their own centered label
        if isNavIdentityMapping {
            return true
        }

        // If key is remapped to a different output, render the label directly
        // (floating labels only exist for base layout characters like A-Z, not for mapped outputs)
        if let info = layerKeyInfo,
           !info.displayLabel.isEmpty,
           info.displayLabel.uppercased() != baseLabel.uppercased()
        {
            return true
        }

        // Zone subtitle as primary label in layer mode (e.g., nav icons from pack zone maps)
        if isLayerMode, zoneSubtitle != nil {
            return true
        }

        // Otherwise, content is Color.clear (floating labels handle it)
        return false
    }

    /// The label to display. See `OverlayKeyFace.label`.
    var effectiveLabel: String {
        face.label(isPressed: isPressed, holdLabel: holdLabel)
    }

    /// Input key name (kanata/TCP) for identity mapping checks
    var inputKeyName: String {
        face.inputKeyName
    }

    /// Whether the overlay should fall back to the base label (keymap or physical)
    var shouldUseBaseLabel: Bool {
        face.shouldUseBaseLabel
    }

    /// Optical adjustments for current label
    var adjustments: OpticalAdjustments {
        OpticalAdjustments.forLabel(effectiveLabel)
    }

    /// Metadata for current label, with shift overrides.
    /// Priority: user's layer customization > system keymap > static lookup
    var metadata: LabelMetadata {
        var meta = LabelMetadata.forLabel(effectiveLabel)
        if let shiftOverride = shiftLabelOverride {
            meta.shiftSymbol = shiftOverride
        }
        if let customShift = layerKeyInfo?.customShiftLabel {
            meta.shiftSymbol = customShift
        }
        return meta
    }

    @Environment(\.services) private var environmentServices

    /// Stands in for the environment's service container when this view is
    /// evaluated outside a rendered hierarchy. Reading `@Environment` on an
    /// uninstalled view produces a SwiftUI runtime warning, so tests that drive
    /// the keycap's styling directly inject the container instead. Nil in the
    /// app, where the environment supplies it.
    var servicesOverride: ServiceContainer?

    var services: ServiceContainer {
        servicesOverride ?? environmentServices
    }

    /// Whether mouse is hovering over this key
    @State var isHovering = false

    /// Cached app icon for launch actions
    @State var appIcon: NSImage?

    /// Cached favicon for URL actions
    @State var faviconImage: NSImage?

    // MARK: - Tab Transition Animation State

    /// Animation progress for launcher mode transition (0 = standard, 1 = launcher)
    @State var launcherTransition: CGFloat = 0
    /// Whether icon should be visible (delayed appearance)
    @State var iconVisible: Bool = false

    /// Per-key animation variation (0.0 to 1.0) based on distance from home row
    /// Home row keys move first and fastest; keys further away are noticeably slower
    var keyAnimationVariation: CGFloat {
        // Home row is at y ≈ 2 (A, S, D, F, G, H, J, K, L row)
        let homeRowY: CGFloat = 2.0
        let maxDistance: CGFloat = 3.0 // Max rows away from home row

        // Distance from home row (0 = home row, higher = further)
        let homeRowDistance = abs(key.y - homeRowY)
        let distanceFactor = min(homeRowDistance / maxDistance, 1.0)

        // Apply power curve to make the difference more dramatic
        // Home row stays near 0, but each row away jumps more significantly
        let dramaticFactor = pow(distanceFactor, 0.7)

        // Small random noise for organic feel (scaled by distance)
        let noise = sin(CGFloat(key.keyCode) * 0.7 + key.x * 0.3) * 0.08

        // Home row: ~0, row±1: ~0.4, row±2: ~0.7, far rows: ~1.0
        return min(1.0, dramaticFactor + noise * distanceFactor)
    }

    /// Per-key delay in milliseconds (home row: 0ms, far keys: up to 60ms)
    var keyAnimationDelayMs: Int {
        Int(keyAnimationVariation * 60)
    }

    /// Per-key spring response (home row: very snappy 0.18, far keys: slow 0.5)
    var keySpringResponse: CGFloat {
        0.18 + keyAnimationVariation * 0.32
    }

    /// Per-key spring damping (home row: bouncy 0.5, far keys: heavy 0.85)
    var keySpringDamping: CGFloat {
        0.5 + keyAnimationVariation * 0.35
    }

    /// Whether this key has an app launch action
    var hasAppLaunch: Bool {
        layerKeyInfo?.appLaunchIdentifier != nil
    }

    /// Whether this key has a system action
    var hasSystemAction: Bool {
        layerKeyInfo?.systemActionIdentifier != nil
    }

    /// Whether this key has a URL mapping
    var hasURLMapping: Bool {
        layerKeyInfo?.urlIdentifier != nil
    }

    /// SF Symbol icon for system action (resolved via IconResolverService)
    var systemActionIcon: String? {
        guard let actionId = layerKeyInfo?.systemActionIdentifier else { return nil }
        return services.iconResolver.systemActionSymbol(for: actionId)
    }

    var body: some View {
        let _ = redrawProbe?.record(key.keyCode)
        keycapBody
    }
}

/// Lets `.equatable()` skip every key that a press did not touch. Without it one
/// press redraws the whole keyboard. A new display input belongs here too:
/// `OverlayKeycapViewEquatableTests` fails until it is added.
extension OverlayKeycapView: @MainActor Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
            && lhs.baseLabel == rhs.baseLabel
            && lhs.isPressed == rhs.isPressed
            && lhs.scale == rhs.scale
            && lhs.actionLegendCapacity == rhs.actionLegendCapacity
            && lhs.isDarkMode == rhs.isDarkMode
            && lhs.isCapsLockOn == rhs.isCapsLockOn
            && lhs.fadeAmount == rhs.fadeAmount
            && lhs.currentLayerName == rhs.currentLayerName
            && lhs.isLoadingLayerMap == rhs.isLoadingLayerMap
            && lhs.layerKeyInfo == rhs.layerKeyInfo
            && lhs.isEmphasized == rhs.isEmphasized
            && lhs.isOneShot == rhs.isOneShot
            && lhs.isCapsWordActive == rhs.isCapsWordActive
            && lhs.holdLabel == rhs.holdLabel
            && lhs.isHoldActive == rhs.isHoldActive
            && lhs.tapHoldIdleLabel == rhs.tapHoldIdleLabel
            && lhs.resolvedFace == rhs.resolvedFace
            && hasSameActions(lhs, rhs)
            && hasSameStyle(lhs, rhs)
    }

    /// The menu only depends on which actions exist. The actions themselves read
    /// the overlay's current state when they run.
    private static func hasSameActions(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.onKeyClick == nil) == (rhs.onKeyClick == nil)
            && (lhs.onKeyDoubleClick == nil) == (rhs.onKeyDoubleClick == nil)
            && (lhs.onKeyRemap == nil) == (rhs.onKeyRemap == nil)
            && (lhs.onKeyReset == nil) == (rhs.onKeyReset == nil)
            && lhs.isResettable == rhs.isResettable
    }

    private static func hasSameStyle(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.colorway == rhs.colorway
            && lhs.layoutTotalWidth == rhs.layoutTotalWidth
            && lhs.useFloatingLabels == rhs.useFloatingLabels
            && lhs.showScoopedHomeRow == rhs.showScoopedHomeRow
            && lhs.isSelected == rhs.isSelected
            && lhs.showsAppliedRemap == rhs.showsAppliedRemap
            && lhs.isHoveredByRule == rhs.isHoveredByRule
            && lhs.isLitByPack == rhs.isLitByPack
            && lhs.isInspectorVisible == rhs.isInspectorVisible
            && lhs.customIcon == rhs.customIcon
            && lhs.shiftLabelOverride == rhs.shiftLabelOverride
            && lhs.isLauncherMode == rhs.isLauncherMode
            && lhs.launcherMapping == rhs.launcherMapping
            && lhs.isKeymapTransitioning == rhs.isKeymapTransitioning
            && lhs.zoneColor == rhs.zoneColor
            && lhs.zoneSubtitle == rhs.zoneSubtitle
    }
}
