import KeyPathCore
import KeyPathRulesCore
import Observation
import SwiftUI

/// View model for the Context HUD, transforming layer key data into grouped entries
@Observable
@MainActor
final class ContextHUDViewModel {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Layer identity for presentation and accessibility.
    var layerName: String = ""
    var sequenceHint: KanataSequenceChange.Hint?
    var page = ShortcutPage()
    var goingBack = false

    func present(_ hint: KanataSequenceChange.Hint, catalog: ShortcutCatalog, inTerminal: Bool = false) {
        let next = catalog.page(for: hint, inTerminal: inTerminal)
        if sequenceHint?.id != hint.id || sequenceHint?.prefix != hint.prefix {
            goingBack = sequenceHint?.id == hint.id && next.depth < page.depth
        }
        sequenceHint = hint
        page = next
    }

    /// Content style determined by the content resolver
    var style: HUDContentStyle = .shortcuts
    /// Mapping groups in the same order as the rule editor.
    var groups: [HUDKeyGroup] = []
    /// Flat list of all entries (for custom views that don't use grouping)
    var allEntries: [HUDKeyEntry] = []
    /// Live KindaVim state snapshot used by mode-aware learning UI.
    var kindaVimState: KindaVimStateAdapter.StateSnapshot?
    /// Presentation mode configured in Rules for leader-hold KindaVim content.
    var kindaVimLeaderHUDMode: KindaVimLeaderHUDMode = .contextualCoach

    /// Key codes currently pressed (for live highlighting)
    var pressedKeyCodes: Set<UInt16> = []
    /// Hold labels keyed by keyCode (for active modifier badge)
    var activeHoldLabels: [UInt16: String] = [:]
    /// Unique hold labels for header badges
    var holdBadges: [String] {
        Array(Set(activeHoldLabels.values)).sorted()
    }

    /// Transform raw layer key data into grouped HUD entries
    /// - Parameters:
    ///   - layerName: The current layer name
    ///   - keyMap: Key code to LayerKeyInfo mapping from LayerKeyMapper
    ///   - collections: All enabled rule collections (for name/color lookup)
    ///   - style: The content style to use
    func update(
        layerName: String,
        keyMap: [UInt16: LayerKeyInfo],
        collections: [RuleCollection],
        style: HUDContentStyle,
        holdLabels: [UInt16: String] = [:],
        kindaVimState: KindaVimStateAdapter.StateSnapshot? = nil,
        kindaVimLeaderHUDMode: KindaVimLeaderHUDMode = .contextualCoach,
        windowManagerName: String? = nil
    ) {
        sequenceHint = nil
        goingBack = false
        self.layerName = layerName
        self.style = style

        // Build collection lookup by UUID
        let collectionLookup = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })

        // Vim Navigation and Neovim Terminal share one presentation (VimLayerReference).
        let vimFamily: Set<UUID> = [RuleCollectionIdentifier.vimNavigation, RuleCollectionIdentifier.neovimTerminal]
        let vimMappingsByCollection: [UUID: [String: KeyMapping]] = Dictionary(uniqueKeysWithValues: vimFamily.map { id in
            (id, Dictionary(
                (collectionLookup[id]?.mappings ?? []).map { ($0.input.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            ))
        })

        let missionControlMappingsByInput: [String: KeyMapping] = Dictionary(
            (collectionLookup[RuleCollectionIdentifier.missionControl]?.mappings ?? []).map { ($0.input.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Filter out transparent keys, identity mappings, and raw HID codes
        let entries: [HUDKeyEntry] = keyMap.compactMap { keyCode, info in
            guard !info.isTransparent else { return nil }

            // Skip raw HID codes (e.g., "k464") — these are unmapped system keys
            if let output = info.outputKey,
               output.lowercased().hasPrefix("k"),
               Int(output.dropFirst()) != nil
            {
                return nil
            }

            // Skip identity mappings the transparent detector missed
            // (e.g., fn→fn where simulator outputs a different code)
            // Only apply to keys without a collection — collection-assigned keys are intentional
            if info.collectionId == nil,
               let output = info.outputKey
            {
                let inputName = OverlayKeyboardView.keyCodeToKanataName(keyCode).lowercased()
                if LayerKeyMapper.normalizeKeyName(inputName) == LayerKeyMapper.normalizeKeyName(output) {
                    return nil
                }
            }

            var keycap = keycapLabel(for: keyCode)
            let color = collectionColor(for: info.collectionId)
            let sfSymbol = info.systemActionIdentifier.flatMap {
                IconResolverService.shared.systemActionSymbol(for: $0)
            }

            // Look up hold label; filter out cases where hold == tap (not a real tap-hold key)
            let holdLabel: String? = {
                guard let label = holdLabels[keyCode], label != info.displayLabel else { return nil }
                return Self.actionName(label)
            }()

            // For VIM entries: use lowercase keycap (vim is case-sensitive),
            // override with vim notation, use English description
            let action: String
            var variant: String?
            var symbolOverride: String?
            if let collectionId = info.collectionId, vimFamily.contains(collectionId),
               let presentation = VimLayerReference.presentation(
                   forInput: Self.vimInput(for: keyCode), style: VimKeyNameStyle.current(for: collectionId, defaults: defaults)
               )
            {
                // Same names as the overlay keycaps and Settings (VimLayerReference).
                keycap = presentation.keyLabel
                action = presentation.title
                variant = vimMappingsByCollection[collectionId]?[Self.vimInput(for: keyCode)].map { VimLayerReference.entry(
                    for: $0,
                    style: VimKeyNameStyle.current(for: collectionId, defaults: defaults)
                ) }
                .flatMap(\.shortcutDetail)
            } else if info.collectionId == RuleCollectionIdentifier.missionControl,
                      let description = missionControlMappingsByInput[Self.vimInput(for: keyCode)]?.description
            {
                // The rule's own names (App Exposé, Show Desktop), not the raw shortcuts.
                action = description
            } else if info.collectionId == RuleCollectionIdentifier.windowManagerMenu, info.isLayerSwitch, let windowManagerName {
                action = windowManagerName
                symbolOverride = "rectangle.split.3x1"
            } else if let vimLabel = info.vimLabel {
                keycap = keycap.lowercased()
                if let override = Self.vimKeycapOverrides[keycap] {
                    keycap = override
                }
                action = Self.vimHUDDescriptions[vimLabel] ?? vimLabel
            } else {
                action = Self.actionName(info.displayLabel)
            }

            return HUDKeyEntry(
                keycap: keycap,
                action: action,
                sfSymbol: symbolOverride ?? sfSymbol,
                appIdentifier: info.appLaunchIdentifier,
                urlIdentifier: info.urlIdentifier,
                holdAction: holdLabel,
                color: color,
                keyCode: keyCode,

                variant: variant
            )
        }.sorted { $0.keyCode < $1.keyCode }

        allEntries = entries

        // Group by collection
        var groupMap: [UUID: (name: String, color: Color, entries: [HUDKeyEntry])] = [:]
        let defaultGroupId = UUID()

        for entry in entries {
            // Find the collection ID for this entry's key
            let collectionId = keyMap[entry.keyCode]?.collectionId ?? defaultGroupId
            if groupMap[collectionId] == nil {
                let collection = collectionLookup[collectionId]
                let name = collection?.name ?? String(localized: "Keys", comment: "Layer HUD group name for keys without a collection")
                let color = collectionColor(for: collectionId == defaultGroupId ? nil : collectionId)
                groupMap[collectionId] = (name: name, color: color, entries: [])
            }
            groupMap[collectionId]?.entries.append(entry)
        }

        // Split Vim Navigation and Neovim Terminal into the same groups as Settings:
        // Move, Edit, Search, Clipboard, in Settings order (h j k l, Start, End, ...).
        var vimSubGroups: [HUDKeyGroup] = []
        let order = VimCategory.allCases.flatMap(\.commandInputs)
        func rank(_ entry: HUDKeyEntry) -> Int {
            order.firstIndex(of: Self.vimInput(for: entry.keyCode)) ?? Int.max
        }
        for collectionId in [RuleCollectionIdentifier.vimNavigation, RuleCollectionIdentifier.neovimTerminal] {
            guard let familyGroup = groupMap.removeValue(forKey: collectionId) else { continue }
            var subGroupEntries: [String: (order: Int, entries: [HUDKeyEntry])] = [:]
            for entry in familyGroup.entries {
                let category = VimLayerReference.presentation(forInput: Self.vimInput(for: entry.keyCode))?.category
                let sub = category.map { (name: $0.title, order: VimCategory.allCases.firstIndex(of: $0) ?? 99) }
                    ?? (name: String(localized: "Other", comment: "Layer HUD group name for uncategorized Vim keys"), order: 99)
                subGroupEntries[sub.name, default: (order: sub.order, entries: [])].entries.append(entry)
            }
            for (name, group) in subGroupEntries {
                vimSubGroups.append(HUDKeyGroup(
                    name: name, color: familyGroup.color,
                    entries: group.entries.sorted { rank($0) < rank($1) }, sortOrder: group.order
                ))
            }
        }

        // KindaVim used to ship as a rule collection whose entries were split
        // into sub-groups here. The collection is retired (KindaVim is now a
        // visual-only pack); the .kindaVimLearning style is its own view and
        // doesn't read `groups[]`. Nothing to do for KindaVim in this pass.

        // Split Vallack Navigation entries into hand sub-groups using sectionBreak/sectionLabel
        if let vallackGroup = groupMap[RuleCollectionIdentifier.vallackNavigation],
           let vallackCollection = collectionLookup[RuleCollectionIdentifier.vallackNavigation]
        {
            groupMap.removeValue(forKey: RuleCollectionIdentifier.vallackNavigation)

            // Walk the collection's mapping order to determine which section each input belongs to
            var sectionForInput: [String: Int] = [:]
            var sectionLabels: [Int: String] = [0: vallackCollection.name]
            var currentSection = 0
            for m in vallackCollection.mappings {
                if m.sectionBreak { currentSection += 1 }
                if let label = m.sectionLabel { sectionLabels[currentSection] = label }
                sectionForInput[m.input.lowercased()] = currentSection
            }

            // Classify HUD entries into sections, override action with description
            var sectionEntries: [Int: [HUDKeyEntry]] = [:]
            var mappingsByInput: [String: KeyMapping] = [:]
            for m in vallackCollection.mappings {
                mappingsByInput[m.input.lowercased()] = m
            }

            for entry in vallackGroup.entries {
                let kanataName = OverlayKeyboardView.keyCodeToKanataName(entry.keyCode).lowercased()
                let inputKey = mappingsByInput[kanataName] != nil
                    ? kanataName
                    : Self.punctuationShortNames[kanataName] ?? kanataName
                let mapping = mappingsByInput[inputKey]
                let section = sectionForInput[inputKey] ?? 0

                let action = mapping?.description ?? entry.action
                let updated = HUDKeyEntry(
                    keycap: entry.keycap, action: action, sfSymbol: entry.sfSymbol,
                    appIdentifier: entry.appIdentifier, urlIdentifier: entry.urlIdentifier,
                    holdAction: entry.holdAction, color: entry.color, keyCode: entry.keyCode
                )
                sectionEntries[section, default: []].append(updated)
            }

            for (index, entries) in sectionEntries.sorted(by: { $0.key < $1.key }) {
                let label = sectionLabels[index] ?? vallackCollection.name
                vimSubGroups.append(HUDKeyGroup(
                    name: label, color: vallackGroup.color,
                    entries: entries, sortOrder: index
                ))
            }
        }

        groups = (groupMap.values
            .map { HUDKeyGroup(name: $0.name, color: $0.color, entries: $0.entries) }
            + vimSubGroups)
            .sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }

        if style == .shortcuts { page = ShortcutPage(layer: layerName, groups: groups) }

        if style == .kindaVimLearning {
            self.kindaVimState = kindaVimState
            self.kindaVimLeaderHUDMode = kindaVimLeaderHUDMode
        } else {
            self.kindaVimState = nil
            self.kindaVimLeaderHUDMode = .contextualCoach
        }
    }

    /// Show a window manager's own shortcuts: the key to press, and the full shortcut to learn.
    func update(menu: WindowManagerMenu) {
        clear()
        layerName = WindowManagerMenu.layer
        let color = collectionColor(for: RuleCollectionIdentifier.windowManagerMenu)
        let sections = Dictionary(grouping: menu.listLines) { $0[0].shortcut.kind.section }
        groups = sections.sorted { $0.key.rawValue < $1.key.rawValue }.map { section, lines in
            HUDKeyGroup(name: section.title, color: color, entries: lines.compactMap { line in
                let row = line[0], last = line[line.count - 1]
                guard let keyCode = KanataKeyCodeMap.keyCode(for: row.key), let lastCode = KanataKeyCodeMap.keyCode(for: last.key) else { return nil }
                let label = Self.navigationKeySymbols[row.key] ?? keycapLabel(for: keyCode)
                let keycap = label + (line.count > 1 ? "–\(keycapLabel(for: lastCode))" : "")
                return HUDKeyEntry(
                    keycap: row.held.symbols + keycap, action: row.title(through: last), sfSymbol: row.shortcut.symbol,
                    appIdentifier: nil, urlIdentifier: nil, holdAction: nil, color: color, keyCode: keyCode,
                    variant: row.shortcut.modifiers.symbols + keycap
                )
            }, sortOrder: section.rawValue)
        }
        allEntries = groups.flatMap(\.entries)
        page = ShortcutPage(layer: layerName, groups: groups)
    }

    /// Clear all HUD data
    func clear() {
        sequenceHint = nil
        page = ShortcutPage()
        layerName = ""
        style = .shortcuts
        groups = []
        allEntries = []
        kindaVimState = nil
        kindaVimLeaderHUDMode = .contextualCoach
        pressedKeyCodes = []
        activeHoldLabels = [:]
    }

    // MARK: - Private Helpers

    /// Kanata full names → short symbol names used in KeyMapping.input
    static let punctuationShortNames: [String: String] = [
        "semicolon": ";",
        "apostrophe": "'",
        "comma": ",",
        "dot": ".",
        "slash": "/",
        "backslash": "\\",
        "leftbrace": "[",
        "rightbrace": "]",
        "equal": "=",
        "minus": "-",
        "grave": "`",
    ]

    /// As macOS menus show them.
    private static let navigationKeySymbols = [
        "left": "←", "down": "↓", "up": "↑", "right": "→",
        "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    ]

    /// Punctuation key names → display symbols
    private static let keycapSymbols: [String: String] = [
        "SLASH": "/",
        "DOT": ".",
        "COMMA": ",",
        "SEMICOLON": ";",
        "APOSTROPHE": "'",
        "BACKSLASH": "\\",
        "LBRACKET": "[",
        "RBRACKET": "]",
        "EQUAL": "=",
        "MINUS": "-",
        "GRAVE": "`",
        "ENTER": "↩",
        "TAB": "⇥",
        "SPACE": "␣",
        "BACKSPACE": "⌫",
        "RIGHTSHIFT": "⇧R",
    ]

    /// VIM keycap overrides — show vim motion instead of physical key
    private static let vimKeycapOverrides: [String: String] = [
        "4": "$",
    ]

    /// The input key for a key code, as rules name it ("/" not "slash", "," not "comma").
    static func vimInput(for keyCode: UInt16) -> String {
        let name = OverlayKeyboardView.keyCodeToKanataName(keyCode).lowercased()
        return ["slash": "/", "comma": ",", "dot": "."][name] ?? name
    }

    /// VIM English descriptions for the HUD action column
    private static let vimHUDDescriptions: [String: String] = [
        "←": String(localized: "← left", comment: "Vim action shown in the layer HUD"),
        "↓": String(localized: "↓ down", comment: "Vim action shown in the layer HUD"),
        "↑": String(localized: "↑ up", comment: "Vim action shown in the layer HUD"),
        "→": String(localized: "→ right", comment: "Vim action shown in the layer HUD"),
        "0": String(localized: "line start", comment: "Vim action shown in the layer HUD"),
        "$": String(localized: "line end", comment: "Vim action shown in the layer HUD"),
        "a": String(localized: "append", comment: "Vim action shown in the layer HUD"),
        "gg": String(localized: "doc top / bottom", comment: "Vim action shown in the layer HUD"),
        "find": String(localized: "find", comment: "Vim action shown in the layer HUD"),
        "next": String(localized: "next / prev match", comment: "Vim action shown in the layer HUD"),
        "yank": String(localized: "copy", comment: "Vim action shown in the layer HUD"),
        "put": String(localized: "paste", comment: "Vim action shown in the layer HUD"),
        "del": String(localized: "fwd delete", comment: "Vim action shown in the layer HUD"),
        "redo": String(localized: "redo", comment: "Vim action shown in the layer HUD"),
        "d": String(localized: "delete previous word", comment: "Vim action shown in the layer HUD"),
        "undo": String(localized: "undo", comment: "Vim action shown in the layer HUD"),
        "o": String(localized: "open line below/above", comment: "Vim action shown in the layer HUD"),
        // KindaVim word motion extras
        "w": String(localized: "word →", comment: "Vim action shown in the layer HUD"),
        "b": String(localized: "← word", comment: "Vim action shown in the layer HUD"),
        "e": String(localized: "end word", comment: "Vim action shown in the layer HUD"),
    ]

    /// A list has room for the word where a keycap has only the symbol.
    private static func actionName(_ label: String) -> String {
        switch label {
        case "✦": String(localized: "Hyper")
        case "◆", "◇": String(localized: "Meh")
        default: label
        }
    }

    /// Convert key code to a display label for the keycap
    private func keycapLabel(for keyCode: UInt16) -> String {
        if keyCode == 57 { return String(localized: "Caps Lock") }
        let name = OverlayKeyboardView.keyCodeToKanataName(keyCode)
        let upper = name.uppercased()
        // Show symbol for punctuation keys
        if let symbol = Self.keycapSymbols[upper] {
            return symbol
        }
        return upper
    }

    /// Same color the overlay gives this rule's keys (one table, so the two never drift).
    private func collectionColor(for collectionId: UUID?) -> Color {
        KeycapSymbols.collectionColor(for: collectionId)
    }
}
