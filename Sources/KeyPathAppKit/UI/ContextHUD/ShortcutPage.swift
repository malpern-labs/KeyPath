import KeyPathRulesCore
import SwiftUI

/// A snapshot for rendering, never a second matcher. Sequence order and
/// selection come from the same engine event, including handwritten paths.
struct ShortcutPage: Equatable {
    struct Row: Equatable {
        var key: String
        var title: String
        var symbol: String
        var color: Color
        var detail: String?
        var section: String?
        var keyCode: UInt16?
        var opensList = false
    }

    var id = ""
    var depth = 0
    var rows: [Row] = []
    var selection: Int?

    init() {}

    init(layer: String, groups: [HUDKeyGroup]) {
        id = layer
        for group in groups {
            for (index, entry) in group.entries.enumerated() {
                rows.append(Row(
                    key: entry.keycap, title: entry.action,
                    symbol: entry.sfSymbol ?? Self.icon(for: entry.action, fallback: Self.category(layer).symbol),
                    color: entry.color, detail: [entry.holdAction, entry.variant].compactMap { $0 }.nilIfEmptyJoined,
                    section: index == 0 && groups.count > 1 ? group.name : nil, keyCode: entry.keyCode
                ))
            }
        }
    }

    static func category(_ layer: String) -> (symbol: String, color: Color) {
        switch layer.lowercased() {
        case "nav", "navigation": ("location", .blue)
        case "window", "windows", "snap": ("rectangle.on.rectangle", .purple)
        case "media": ("music.note", .pink)
        case "symbols", "symbol", "sym": ("curlybraces", .orange)
        case "launcher": ("square.grid.2x2", .teal)
        default: ("square.stack", .indigo)
        }
    }

    static func icon(for title: String, fallback: String) -> String {
        switch title.lowercased() {
        case "left", "move left", "←": "arrow.left"
        case "right", "move right", "→": "arrow.right"
        case "up", "move up", "↑": "arrow.up"
        case "down", "move down", "↓": "arrow.down"
        case "home", "start of line", "line start": "arrow.left.to.line"
        case "end", "end of line", "line end": "arrow.right.to.line"
        case "top of document", "first line": "arrow.up.to.line"
        case "find", "search": "magnifyingglass"
        case "append": "text.append"
        case "new line below", "open line below": "return"
        case "window management": "rectangle.on.rectangle"
        case "page up", "pgup": "arrow.up.to.line"
        case "page down", "pgdn": "arrow.down.to.line"
        case "left half": "rectangle.lefthalf.filled"
        case "right half": "rectangle.righthalf.filled"
        case "maximize", "full screen": "arrow.up.left.and.arrow.down.right"
        case "center": "rectangle.center.inset.filled"
        case "play/pause", "play or pause": "playpause.fill"
        case "next track": "forward.end.fill"
        case "previous track": "backward.end.fill"
        case "volume up": "speaker.wave.3.fill"
        case "volume down": "speaker.wave.1.fill"
        case "mute": "speaker.slash.fill"
        default: KeycapSymbols.sfSymbolForAction(title) ?? fallback
        }
    }
}

extension VimLayerReferenceEntry {
    var shortcutDetail: String? {
        [shift, ctrl].compactMap { $0 }.map { "\($0.label) \($0.title)" }.nilIfEmptyJoined
    }
}

private extension [String] {
    var nilIfEmptyJoined: String? {
        isEmpty ? nil : joined(separator: " · ")
    }
}

/// Index display names once when rules change. A missing label must never
/// remove a valid key, change the cursor index, or delay a shortcut.
@MainActor
struct ShortcutCatalog {
    private struct Label {
        let title: String
        let layer: String
        let symbol: String?
        let branch: Bool
    }

    struct ActionLabel {
        let title: String
        var shift: String?
        var ctrl: String?
        var symbol: String?
        var owner: String?
        var ownerID: UUID?
        var action: KeyAction?

        func detail(for key: String) -> String? {
            [shift.map { "⇧\(key) \($0)" }, ctrl.map { "⌃\(key) \($0)" }].compactMap { $0 }.nilIfEmptyJoined
        }
    }

    private var paths: [String: Label] = [:]
    private var titles: [String: [String: ActionLabel]] = [:]
    private var terminalTitles: [String: [String: ActionLabel]] = [:]
    private var originalLayers: [String: String] = [:]

    init(collections: [RuleCollection] = [], editing: SequencesConfig? = nil, defaults: UserDefaults = .standard) {
        let enabled = collections.filter(\.isEnabled)
        let definitions = editing?.sequences ?? enabled.flatMap { $0.configuration.sequencesConfig?.sequences ?? [] }
        let targets = Set(definitions.compactMap { $0.targetLayer?.kanataName })
        for definition in definitions {
            let path = definition.keys.map(Self.normalized).joined(separator: " ")
            switch definition.action {
            case .group:
                paths[path] = Label(title: definition.name, layer: "", symbol: "folder", branch: true)
            case let .perform(action):
                paths[path] = Label(title: definition.name, layer: "", symbol: Self.symbol(for: action), branch: false)
            case let .activateLayer(layer):
                paths[path] = Label(title: definition.name, layer: layer.kanataName, symbol: nil, branch: layer.kanataName != "launcher")
            }
        }
        for collection in enabled where targets.contains(collection.targetLayer.kanataName) {
            let layer = collection.targetLayer.kanataName
            guard layer != "launcher" else { continue }
            let isTerminal = collection.id == RuleCollectionIdentifier.neovimTerminal
            let vimStyle = (isTerminal || collection.id == RuleCollectionIdentifier.vimNavigation)
                ? VimKeyNameStyle.current(for: collection.id, defaults: defaults) : nil
            for mapping in KanataConfiguration.effectiveMappings(for: collection) {
                guard KanataKeyConverter.chordKeys(in: mapping.input) == nil else { continue }
                let key = Self.normalized(mapping.input)
                var label: ActionLabel
                if let vimStyle, let ref = VimLayerReference.presentation(forInput: key, style: vimStyle) {
                    let entry = VimLayerReference.entry(for: mapping, style: vimStyle)
                    // A Vim mnemonic like gg is not the physical key to press.
                    label = ActionLabel(title: ref.title, shift: entry.shift?.title, ctrl: entry.ctrl?.title)
                } else if let description = mapping.description, !description.isEmpty {
                    label = ActionLabel(title: description)
                } else if case .rawKanata = mapping.action {
                    label = ActionLabel(title: String(localized: "From config"))
                } else {
                    label = ActionLabel(title: mapping.action.displayName)
                }
                label.owner = collection.name
                label.ownerID = collection.id
                if isTerminal {
                    terminalTitles[layer, default: [:]][key] = label
                } else {
                    titles[layer, default: [:]][key] = label
                }
            }
        }
        for definition in definitions where !definition.bindings.isEmpty {
            guard let layer = definition.destinationLayer, let base = definition.targetLayer?.kanataName else { continue }
            originalLayers[layer] = base
            var rows = titles[base, default: [:]]
            var terminal = terminalTitles[base, default: [:]]
            for (input, edit) in definition.bindings {
                let key = Self.normalized(input)
                terminal[key] = nil
                switch edit {
                case .omit:
                    rows[key] = nil
                case let .perform(action):
                    rows[key] = ActionLabel(title: LeaderAction.title(for: action), symbol: Self.symbol(for: action), action: action)
                case let .original(source):
                    let old = Self.normalized(source)
                    rows[key] = titles[base]?[old]
                    terminal[key] = terminalTitles[base]?[old]
                }
            }
            titles[layer] = rows
            terminalTitles[layer] = terminal
        }
    }

    func actions(for layer: String) -> [String: ActionLabel] {
        titles[layer, default: [:]]
    }

    static func symbol(for action: KeyAction) -> String {
        if case .launchApp = action { return "app" }
        let choice = LeaderAction.choices.first { $0.action == action }
        return ShortcutPage.icon(for: choice?.title ?? action.displayName, fallback: choice?.symbol ?? "bolt")
    }

    func page(for hint: KanataSequenceChange.Hint, inTerminal: Bool = false) -> ShortcutPage {
        var page = ShortcutPage()
        let prefix = hint.prefix.split(separator: " ").map { Self.normalized(String($0)) }
        let layer = hint.menu?.layer?.lowercased()
        page.id = "\(hint.id)/\(hint.prefix)/\(layer ?? "")"
        page.depth = prefix.count
        page.selection = hint.menu?.selected
        let branches = Set(hint.menu?.branches ?? [])
        page.rows = hint.nextKeys.enumerated().map { index, raw in
            let key = Self.normalized(raw)
            let cap = Self.label(raw)
            var detail: String?
            let path = paths[(prefix + [key]).joined(separator: " ")]
            let opensList = branches.contains(index) || (hint.menu == nil && path?.branch == true)
            let category = ShortcutPage.category(layer.flatMap { originalLayers[$0] } ?? layer ?? path?.layer ?? "")
            let title: String
            let symbol: String
            if let layer {
                let terminal = inTerminal ? terminalTitles[layer]?[key] : nil
                let label = terminal ?? titles[layer]?[key]
                title = label?.title ?? String(localized: "From config")
                detail = label?.detail(for: cap)
                symbol = label?.symbol ?? ShortcutPage.icon(for: title, fallback: category.symbol)
            } else if let path {
                title = path.title
                symbol = path.symbol ?? category.symbol
            } else if opensList {
                title = String(localized: "Shortcuts")
                symbol = "folder"
            } else {
                title = String(localized: "From config")
                symbol = "text.below.photo"
            }
            return ShortcutPage.Row(key: cap, title: title, symbol: symbol, color: category.color, detail: detail, opensList: opensList)
        }
        return page
    }

    static func normalized(_ key: String) -> String {
        KeyNames.key(key)?.character ?? LayerKeyMapper.normalizeKeyName(key)
    }

    static func label(_ key: String) -> String {
        var remaining = key[...]
        var modifiers = ""
        for (prefix, symbol) in [("S-", "⇧"), ("C-", "⌃"), ("A-", "⌥"), ("AG-", "R⌥"), ("M-", "⌘")] {
            if remaining.hasPrefix(prefix) {
                modifiers += symbol
                remaining = remaining.dropFirst(prefix.count)
            }
        }
        var name = normalized(String(remaining))
        name = ["esc": "escape", "del": "delete"][name] ?? name
        return modifiers + (name.count == 1 ? name.uppercased() : name.capitalized)
    }
}
