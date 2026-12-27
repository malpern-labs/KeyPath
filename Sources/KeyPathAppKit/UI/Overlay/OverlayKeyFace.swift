import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// What one key shows on the current layer: which kind of key it is there, its
/// color, its label and its icon. Worked out once from the layer and the
/// person's rules, with nothing about the screen in it, so every renderer
/// (the SwiftUI keycaps, the Metal keyboard) draws the same answer.
///
/// What changes while typing (pressed, held, the hold label) is passed to the
/// few functions that need it and is never stored here.
struct OverlayKeyFace: Equatable {
    /// What every key on the keyboard shares.
    struct Context: Equatable {
        var layerName = "base"
        var isLauncherMode = false
        var unmappedStyle = UnmappedLayerKeyStyle.baseLayer
        var labelStyle = LayerKeyLabelStyle.today

        var lowercasedLayerName: String {
            layerName.lowercased()
        }

        var isBaseLayer: Bool {
            lowercasedLayerName == "base"
        }

        /// "Inline" layers render like the base layer: unmapped keys keep their
        /// normal appearance, mapped keys swap in their action.
        var isInlineLayer: Bool {
            OverlayKeyFace.inlineLayerNames.contains(lowercasedLayerName)
        }

        /// A layer other than base that styles the whole keyboard as a layer.
        /// One key can still leave this style: see `OverlayKeyFace.isLayerMode`.
        var isLayerStyled: Bool {
            !isLauncherMode && !isInlineLayer && !isBaseLayer
        }

        var isNavLayer: Bool {
            lowercasedLayerName == "nav" || lowercasedLayerName == "navigation"
        }
    }

    /// A highlight the engine reports for the key, strongest first.
    enum Highlight: Equatable {
        case none
        case capsWord
        case oneShot
        case emphasized
    }

    /// Which of the key styles draws this key.
    enum Route: Equatable {
        case touchId
        case launcher
        case layer
        case base
    }

    /// The key's color, by meaning. A renderer turns it into its own color type.
    enum Fill: Equatable {
        case holdActive
        case pressed
        case zone(Color)
        case capsWord
        case oneShot
        case emphasized
        case launcherMapped
        case dark
        case collection(UUID?)
        /// No fill: the key is drawn as an outline.
        case outline
        case inlineWash
        case alpha
        case modifier
        case accent
    }

    /// The main thing a key shows.
    enum Glyph: Equatable {
        case none
        case text(String)
        /// A short word from a Vim rule, shown as written.
        case word(String)
        case arrow(String)
        case symbol(String)
        /// A symbol sent by a rule (push-msg), drawn in the accent color.
        case customSymbol(String)
        case systemActionSymbol(String)
        case appIcon
        case favicon
    }

    /// How a key on a layer is laid out.
    enum LayerContent: Equatable {
        case navIdentity(String)
        case windowManager
        case fnKey
        /// A pack's label for a key with no mapping of its own.
        case zoneSubtitle(Glyph)
        case windowSymbol(String)
        /// The action in the center. `cornerOpacity` is nil when the key's own
        /// label is not shown in the corner.
        case action(Glyph, cornerOpacity: Double?)
        case unmapped
    }

    static let inlineLayerNames: Set<String> = ["home-arrows"]

    static let arrowLabels: Set<String> = ["←", "→", "↑", "↓"]

    // MARK: - Inputs

    let key: PhysicalKey
    let baseLabel: String
    let info: LayerKeyInfo?
    let launcherMapping: LauncherMapping?
    let zoneColor: Color?
    let zoneSubtitle: String?
    let tapHoldIdleLabel: String?
    let customIcon: String?
    let systemActionSymbol: String?
    let highlight: Highlight
    let showScoopedHomeRow: Bool
    let context: Context

    // MARK: - Worked out once

    /// Kanata's name for the key, for identity checks.
    let inputKeyName: String
    let isInlineLayer: Bool
    /// Identity-style mapping: the mapped output matches the physical key.
    let isIdentityLayerMapping: Bool
    let isNavIdentityMapping: Bool
    /// Whether the layer entry means "nothing active here": transparent,
    /// omitted, or an explicit blocker with no label or output.
    let isVisuallyUnmapped: Bool
    /// Whether the key uses the layer style (action in the center, label in the corner).
    let isLayerMode: Bool
    /// Whether the key has a meaningful mapping on this layer.
    let hasLayerMapping: Bool
    /// Home Row Mods keep the key's letter and show the held modifier below it.
    let rendersHomeRowModSubtitle: Bool
    /// Whether the label falls back to the keymap or physical label.
    let shouldUseBaseLabel: Bool
    /// Utility keys keep their base look in launcher mode.
    let preservesBaseInLauncher: Bool
    let isModifierKey: Bool
    let isAccentKey: Bool
    let isHomeRowKey: Bool
    let isNumpadKey: Bool
    let route: Route
    /// The color while nothing is pressed.
    let restingFill: Fill

    init(
        key: PhysicalKey,
        baseLabel: String,
        info: LayerKeyInfo? = nil,
        launcherMapping: LauncherMapping? = nil,
        zoneColor: Color? = nil,
        zoneSubtitle: String? = nil,
        tapHoldIdleLabel: String? = nil,
        customIcon: String? = nil,
        systemActionSymbol: String? = nil,
        highlight: Highlight = .none,
        showScoopedHomeRow: Bool = false,
        context: Context = Context()
    ) {
        self.key = key
        self.baseLabel = baseLabel
        self.info = info
        self.launcherMapping = launcherMapping
        self.zoneColor = zoneColor
        self.zoneSubtitle = zoneSubtitle
        self.tapHoldIdleLabel = tapHoldIdleLabel
        self.customIcon = customIcon
        self.systemActionSymbol = systemActionSymbol
        self.highlight = highlight
        self.showScoopedHomeRow = showScoopedHomeRow
        self.context = context

        let inputKeyName = OverlayKeyboardView.keyCodeToKanataName(key.keyCode).lowercased()
        self.inputKeyName = inputKeyName
        isInlineLayer = context.isInlineLayer

        let opensSomething = info?.appLaunchIdentifier != nil
            || info?.systemActionIdentifier != nil
            || info?.urlIdentifier != nil

        let isIdentityLayerMapping: Bool = {
            guard let info, info.collectionId != nil, !baseLabel.isEmpty, !opensSomething else { return false }
            let outputMatchesInput = info.outputKey?.lowercased() == inputKeyName
            let displayMatchesInput = !info.displayLabel.isEmpty
                && info.displayLabel.uppercased() == baseLabel.uppercased()
            return outputMatchesInput || displayMatchesInput
        }()
        self.isIdentityLayerMapping = isIdentityLayerMapping
        let isNavIdentityMapping = context.isNavLayer && isIdentityLayerMapping
        self.isNavIdentityMapping = isNavIdentityMapping

        let isVisuallyUnmapped: Bool = {
            guard let info else { return true }
            if info.isTransparent { return true }
            if info.isLayerSwitch { return false }
            if opensSomething { return false }
            if isNavIdentityMapping { return false }
            if key.layoutRole == .narrowModifier { return true }
            if let outputKey = info.outputKey {
                return LayerKeyMapper.normalizeKeyName(outputKey) == LayerKeyMapper.normalizeKeyName(inputKeyName)
            }
            return info.displayLabel.isEmpty || info.displayLabel.uppercased() == baseLabel.uppercased()
        }()
        self.isVisuallyUnmapped = isVisuallyUnmapped

        // Under base-style, an unmapped key leaves layer mode so it renders
        // like the base layer instead of dimming.
        let isLayerMode = context.isLayerStyled
            && !(context.unmappedStyle.keepsBaseLook && isVisuallyUnmapped)
        self.isLayerMode = isLayerMode

        let hasLayerMapping: Bool = {
            guard let info else { return false }
            // Bottom row modifiers look the same on every layer.
            if key.layoutRole == .narrowModifier { return false }
            if info.isTransparent { return false }
            if info.isLayerSwitch || opensSomething { return true }
            if let outputKey = info.outputKey {
                return outputKey.lowercased() != inputKeyName
            }
            return !info.displayLabel.isEmpty && info.displayLabel.lowercased() != inputKeyName
        }()
        self.hasLayerMapping = hasLayerMapping

        rendersHomeRowModSubtitle = {
            guard context.isBaseLayer,
                  let info,
                  info.collectionId == RuleCollectionIdentifier.homeRowMods,
                  let zoneSubtitle,
                  !zoneSubtitle.isEmpty
            else { return false }
            return zoneSubtitle == info.displayLabel
        }()

        shouldUseBaseLabel = {
            guard let info else { return true }
            if info.isTransparent { return true }
            if info.isLayerSwitch || opensSomething { return false }
            // Prefer mapped labels (including modifier-only outputs like Hyper) when they differ from input.
            if !info.displayLabel.isEmpty, info.displayLabel.lowercased() != inputKeyName {
                return false
            }
            if let outputKey = info.outputKey {
                return outputKey.lowercased() == inputKeyName
            }
            return true
        }()

        let preservesBaseInLauncher: Bool = {
            if launcherMapping != nil { return false }
            return switch key.keyCode {
            case 36, 48, 49, 51, 53: true // Return, Tab, Space, Delete, Esc
            case 54, 55, 56, 58, 59, 60, 61, 63: true // Modifiers: Cmd, Shift, Opt, Ctrl, Fn
            case 123, 124, 125, 126: true // Arrow keys
            default: false
            }
        }()
        self.preservesBaseInLauncher = preservesBaseInLauncher

        let lowerBase = baseLabel.lowercased()
        let isModifierKey = Self.modifierLabels.contains { lowerBase.contains($0) }
            || key.width >= 1.5 // Wide keys are typically modifiers
            || key.keyCode == 63 // fn key
            || (key.keyCode >= 54 && key.keyCode <= 61) // modifier key codes
        self.isModifierKey = isModifierKey
        let isAccentKey = Self.accentLabels.contains { lowerBase.contains($0) }
        self.isAccentKey = isAccentKey
        let isHomeRowKey = Self.homeRowKeyCodes.contains(key.keyCode)
        self.isHomeRowKey = isHomeRowKey
        isNumpadKey = Self.numpadKeyCodes.contains(key.keyCode)

        route = if key.layoutRole == .touchId {
            .touchId
        } else if context.isLauncherMode, !preservesBaseInLauncher {
            .launcher
        } else if isLayerMode {
            .layer
        } else {
            .base
        }

        restingFill = {
            switch highlight {
            case .capsWord: return .capsWord
            case .oneShot: return .oneShot
            case .emphasized: return .emphasized
            case .none: break
            }
            // System pack zone coloring (e.g., blue modifiers, orange activators, green nav)
            if let zoneColor { return .zone(zoneColor) }
            if context.isLauncherMode {
                return launcherMapping != nil ? .launcherMapped : .dark
            }
            if isLayerMode {
                // A rule's own color for the keys it maps; dark for the rest.
                if info?.collectionId != nil, hasLayerMapping || isNavIdentityMapping {
                    return .collection(info?.collectionId)
                }
                return context.unmappedStyle == .outlined ? .outline : .dark
            }
            // Inline layer: unmapped keys stay normal; mapped keys take their rule's color.
            // A faint accent wash read as disabled, so it is only the fallback for keys no rule owns.
            if context.isInlineLayer, hasLayerMapping {
                return info?.collectionId == nil ? .inlineWash : .collection(info?.collectionId)
            }
            if context.unmappedStyle.keepsBaseLook, !context.isBaseLayer, isVisuallyUnmapped {
                return .alpha
            }
            if isModifierKey { return .modifier }
            if isAccentKey { return .accent }
            // Kinesis home row keys have a different color (darker/accent shade)
            if showScoopedHomeRow, isHomeRowKey { return .modifier }
            return .alpha
        }()
    }

    // MARK: - While typing

    /// The key's color, given what the engine says is down.
    func fill(isPressed: Bool, isHoldActive: Bool) -> Fill {
        guard isPressed else { return restingFill }
        if isHoldActive { return .holdActive }
        // A pressed activator or zone key stays in its palette.
        if let zoneColor { return .zone(zoneColor) }
        return .pressed
    }

    /// How strongly the whole key is drawn while nothing is pressed: an unused
    /// key on a layer fades under the faded style.
    var restingOpacity: Double {
        context.unmappedStyle == .faded && context.isLayerStyled && isVisuallyUnmapped
            ? Self.fadedOpacity : 1
    }

    static let fadedOpacity = 0.3

    /// The label to show: hold label, then tap-hold idle label, then the pack's
    /// label on a layer, then the layer's mapping, then the keymap or physical label.
    func label(isPressed: Bool, holdLabel: String?) -> String {
        if isPressed, let holdLabel {
            return holdLabel
        }
        if !isPressed,
           let tapHoldIdleLabel,
           !context.isLauncherMode, context.isBaseLayer,
           !TapHoldLabelPrecedence.idleLabelAddsNoNewVisualInformation(
               tapHoldIdleLabel, baseLabel: baseLabel, keyLabel: key.label
           )
        {
            return tapHoldIdleLabel
        }
        // In layer mode, zone subtitles become the primary label (e.g., nav icons)
        if isLayerMode, let zoneSubtitle {
            return zoneSubtitle
        }
        if rendersHomeRowModSubtitle {
            return baseLabel.isEmpty ? key.label : baseLabel
        }
        guard let info else { return baseLabel }
        // An empty display label means no meaningful mapping: fall back to the physical key.
        if info.displayLabel.isEmpty {
            return baseLabel.isEmpty ? key.label : baseLabel
        }
        if shouldUseBaseLabel, baseLabel != key.label {
            return baseLabel
        }
        return info.displayLabel
    }

    /// Whether the keycap always draws this label itself (never a floating label).
    func hasSpecialLabel(effectiveLabel: String) -> Bool {
        Self.specialLabels.contains(key.label)
            || Self.specialLabels.contains(baseLabel)
            || PhysicalLayout.isLayerKeyLabel(key.label)
            || Self.specialLabels.contains(effectiveLabel)
    }

    /// Whether the key is remapped to a different output.
    func isRemapped(isKeymapTransitioning: Bool) -> Bool {
        if isKeymapTransitioning { return false }
        guard let info else { return false }
        return !info.displayLabel.isEmpty && info.displayLabel.uppercased() != baseLabel.uppercased()
    }

    /// An arrow drawn over a letter key that sends that arrow.
    var navOverlaySymbol: String? {
        guard key.layoutRole == .centered, let info else { return nil }
        return Self.arrowLabels.contains(info.displayLabel) ? info.displayLabel : nil
    }

    // MARK: - What a layer key shows

    /// The arrow to draw for a key, or nil. A key's own label wins: `a` (After)
    /// sends → but reads "After", like h/j/k/l read as arrows because their label is an arrow.
    static func arrowGlyph(for info: LayerKeyInfo?) -> String? {
        guard let info else { return nil }
        if let label = info.vimLabel, !label.isEmpty {
            return arrowLabels.contains(label) ? label : nil
        }
        return arrowLabels.contains(info.displayLabel) ? info.displayLabel : nil
    }

    /// How the key is laid out on a layer. An icon that has not loaded falls
    /// back to the next thing the key can show, so say which icons are ready.
    func layerContent(hasAppIcon: Bool, hasFavicon: Bool) -> LayerContent {
        let content = todaysLayerContent(hasAppIcon: hasAppIcon, hasFavicon: hasFavicon)
        guard context.labelStyle != .today else { return content }
        // One thing in the center, the key's own letter in the corner at one strength.
        let corner: Double? = key.layoutRole == .arrow ? nil : Self.cornerOpacity
        switch content {
        case .navIdentity:
            // A key that opens another layer names it; one that sends itself keeps its letter.
            guard info?.isLayerSwitch == true, let word = Self.layerWord(for: info?.collectionId) else { return content }
            if context.labelStyle == .layerIcon, let icon = Self.layerIcon(for: info?.collectionId) {
                // The layer picker's own icon for that layer, so the two match.
                return .action(.symbol(icon), cornerOpacity: corner)
            }
            return .action(.word(word), cornerOpacity: corner)
        case let .zoneSubtitle(glyph), let .action(glyph, _):
            return .action(glyph, cornerOpacity: corner)
        case let .windowSymbol(symbol):
            return .action(.symbol(symbol), cornerOpacity: corner)
        case .windowManager, .fnKey, .unmapped:
            return content
        }
    }

    static let cornerOpacity = 0.7

    /// The layer picker's icon for the layer a pack's key opens.
    static func layerIcon(for collectionId: UUID?) -> String? {
        let layer: String? = switch collectionId {
        case RuleCollectionIdentifier.windowSnapping: "window"
        case RuleCollectionIdentifier.windowManagerMenu: WindowManagerMenu.layer
        case RuleCollectionIdentifier.symbolLayer: "sym"
        case RuleCollectionIdentifier.numpadLayer: "num"
        case RuleCollectionIdentifier.funLayer: "fun"
        case RuleCollectionIdentifier.launcher: "launcher"
        case RuleCollectionIdentifier.neovimTerminal: "neovim"
        default: nil
        }
        return layer.map(LayerInfo.iconName(for:))
    }

    /// The word for a key that opens a pack's layer.
    static func layerWord(for collectionId: UUID?) -> String? {
        switch collectionId {
        case RuleCollectionIdentifier.windowSnapping: String(localized: "Window")
        case RuleCollectionIdentifier.windowManagerMenu: String(localized: "Tiling")
        case RuleCollectionIdentifier.symbolLayer: String(localized: "Symbol")
        case RuleCollectionIdentifier.numpadLayer: String(localized: "Numpad")
        case RuleCollectionIdentifier.funLayer: String(localized: "Fn keys")
        case RuleCollectionIdentifier.launcher: String(localized: "Launch")
        case RuleCollectionIdentifier.neovimTerminal: String(localized: "Neovim")
        default: nil
        }
    }

    private func todaysLayerContent(hasAppIcon: Bool, hasFavicon: Bool) -> LayerContent {
        let isArrowKey = key.layoutRole == .arrow
        if isNavIdentityMapping {
            return .navIdentity(baseLabel.uppercased())
        }
        if let legends = info?.windowManagerLegends, !legends.isEmpty {
            return .windowManager
        }
        guard hasLayerMapping || zoneSubtitle != nil else { return .unmapped }
        if key.label == "fn" {
            return .fnKey
        }
        if let zoneSubtitle, !hasLayerMapping {
            return .zoneSubtitle(Self.zoneSubtitleGlyph(zoneSubtitle))
        }
        if context.lowercasedLayerName.contains("window"),
           let symbol = KeycapSymbols.windowActionSymbol(
               from: info?.displayLabel ?? "", layerName: context.layerName
           )
        {
            return .windowSymbol(symbol)
        }
        let isArrowAction = Self.arrowGlyph(for: info) != nil
        let displayLabel = info?.displayLabel ?? ""
        let hasActionSymbol = KeycapSymbols.sfSymbolForAction(displayLabel) != nil
            || LabelMetadata.sfSymbol(forOutputLabel: displayLabel) != nil
        let cornerOpacity: Double? = isArrowKey || isArrowAction ? nil : (hasActionSymbol ? 0.25 : 0.7)
        return .action(
            layerActionGlyph(hasAppIcon: hasAppIcon, hasFavicon: hasFavicon),
            cornerOpacity: cornerOpacity
        )
    }

    /// The action in the center of a mapped layer key.
    func layerActionGlyph(hasAppIcon: Bool, hasFavicon: Bool) -> Glyph {
        if let customIcon { return .customSymbol(customIcon) }
        // Every key also holds the icon of its Quick Launcher shortcut, ready for
        // that layer. On any other layer an icon shows only if the key opens something there.
        if hasAppIcon, info?.appLaunchIdentifier != nil { return .appIcon }
        if hasFavicon, info?.urlIdentifier != nil { return .favicon }
        if let systemActionSymbol { return .systemActionSymbol(systemActionSymbol) }
        guard let info else { return .none }
        if let arrow = Self.arrowGlyph(for: info) { return .arrow(arrow) }
        if let vimLabel = info.vimLabel, !vimLabel.isEmpty { return .word(vimLabel) }
        guard !info.displayLabel.isEmpty else { return .none }
        if !KeycapSymbols.isModifierOrSpecialKey(info.displayLabel) {
            if let symbol = KeycapSymbols.sfSymbolForAction(info.displayLabel) { return .symbol(symbol) }
            if let symbol = LabelMetadata.sfSymbol(forOutputLabel: info.displayLabel) { return .symbol(symbol) }
        }
        return .text(info.displayLabel)
    }

    static func zoneSubtitleGlyph(_ subtitle: String) -> Glyph {
        if arrowLabels.contains(subtitle) { return .arrow(subtitle) }
        if let symbol = KeycapSymbols.sfSymbolForAction(subtitle) { return .symbol(symbol) }
        return .text(subtitle)
    }

    // MARK: - Home Row Mods

    /// The held modifier to show under a Home Row Mods key on the base layer.
    static func homeRowModSubtitle(for info: LayerKeyInfo?, key: PhysicalKey, context: Context) -> String? {
        guard context.isBaseLayer,
              key.layoutRole == .centered,
              let info,
              info.collectionId == RuleCollectionIdentifier.homeRowMods,
              !info.displayLabel.isEmpty,
              !info.isTransparent,
              !info.isLayerSwitch,
              info.appLaunchIdentifier == nil,
              info.systemActionIdentifier == nil,
              info.urlIdentifier == nil
        else { return nil }
        return info.displayLabel
    }

    // MARK: - Tables

    private static let modifierLabels = [
        "⇧", "⌃", "⌥", "⌘", "fn", "shift", "ctrl", "control", "opt", "option", "alt", "cmd", "command", "⇪", "caps",
    ]

    private static let accentLabels = ["⏎", "↵", "return", "enter", "esc", "escape", "⌫", "delete", "⇥", "tab"]

    /// Home row key codes (A, S, D, F, J, K, L, ;)
    private static let homeRowKeyCodes: Set<UInt16> = [0, 1, 2, 3, 38, 40, 37, 41]

    /// Numpad keys do not show shift symbols.
    static let numpadKeyCodes: Set<UInt16> = [
        65, 67, 69, 71, 75, 76, 78, 81, // operators and special
        82, 83, 84, 85, 86, 87, 88, 89, 91, 92, // numbers 0-9
    ]

    /// Labels the keycap always draws itself: navigation keys, system keys, the number row.
    static let specialLabels: Set<String> = [
        "Home", "End", "PgUp", "PgDn", "Del", "Lyr", "Fn", "Mod", "✦", "◆",
        "↩", "⌫", "⇥", "⇪", "esc", "⎋",
        "◀", "▶", "▲", "▼", "←", "→", "↑", "↓",
        "`", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=",
        "prt", "scr", "pse",
        "ins", "del", "home", "end", "pgup", "pgdn",
        "INS", "DEL", "HOME", "END", "PGUP", "PGDN",
        "⌦",
        "num",
        "mute", "v-", "v+",
        "play", "next", "prev", "stop", "eject",
        "bri+", "bri-",
        "clr", "CLR", "/", "*", "+", ".",
        "§", "#",
        "¥", "英数", "かな", "_", "^", ":", "@", "fn", "Fn",
        "kana", "henk", "mhen",
        "~", "(", ")", "{", "}", "<", ">",
        "help",
        "☰", "▤",
        "⏎", "⌅",
        "Shift", "shift", "⇧",
        "Control", "control", "Ctrl", "ctrl", "⌃",
        "Option", "option", "Alt", "alt", "⌥",
        "Command", "command", "Cmd", "cmd", "⌘",
        "Lower", "lower", "Lwr", "lwr",
        "Raise", "raise", "Rse", "rse",
        "Adjust", "adjust", "Adj", "adj",
    ]
}

// MARK: - SwiftUI colors

extension OverlayKeyFace.Fill {
    /// The fill as the SwiftUI overlay draws it.
    func color(colorway: GMKColorway) -> Color {
        switch self {
        case .holdActive, .capsWord: KeyPathColors.layerModifier
        case .pressed: Color.accentColor
        case let .zone(color): color
        case .oneShot: KeyPathColors.layerTeal
        case .emphasized: KeyPathColors.layerOrange
        case .launcherMapped: KeyPathColors.keycapMapped
        case .dark: KeyPathColors.keycapDark
        case let .collection(id): KeycapSymbols.collectionColor(for: id)
        case .outline: Color.clear
        case .inlineWash: Color.accentColor.opacity(0.15)
        case .alpha: colorway.alphaBaseColor
        case .modifier: colorway.modBaseColor
        case .accent: colorway.accentBaseColor
        }
    }
}

extension OverlayKeyFace.Highlight {
    init(isCapsWordActive: Bool, isOneShot: Bool, isEmphasized: Bool) {
        self = if isCapsWordActive {
            .capsWord
        } else if isOneShot {
            .oneShot
        } else if isEmphasized {
            .emphasized
        } else {
            .none
        }
    }
}
