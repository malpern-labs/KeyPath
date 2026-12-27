import Foundation

/// A window manager shortcut that something else on this Mac also answers to.
///
/// KeyPath can see three things: macOS's own keyboard shortcuts, shortcuts its
/// own rules send, and whether a Hyper key is in use. It cannot see shortcuts
/// other apps hold: asking macOS whether one is free reported a taken one as
/// free. Those are `.unchecked`, for the person to try.
package struct ShortcutClash: Equatable, Sendable {
    package enum Party: Equatable, Sendable {
        /// A shortcut turned on in System Settings › Keyboard › Keyboard Shortcuts.
        case macOS(name: String)
        /// A KeyPath rule that sends the same shortcut.
        case keyPathRule(name: String, rule: Rule)
        /// Every modifier at once, while a Hyper key sends exactly that: any
        /// app's Hyper shortcut on this key fires too. Not known to clash.
        case unchecked
    }

    /// The rule to turn off: a rule group, or one of the person's own rules.
    package enum Rule: Hashable, Sendable {
        case collection(UUID)
        case custom(UUID)
    }

    package let shortcut: WindowManagerShortcut
    package let party: Party

    package init(shortcut: WindowManagerShortcut, party: Party) {
        self.shortcut = shortcut
        self.party = party
    }

    package var isKnown: Bool {
        party != .unchecked
    }
}

/// One keyboard shortcut, whoever owns it.
package struct OwnedShortcut: Equatable, Sendable {
    package let name: String
    package let modifiers: WindowManagerShortcut.Modifiers
    /// Kanata's name for the key.
    package let key: String
    /// The KeyPath rule that sends it, when one does.
    package let rule: ShortcutClash.Rule?

    package init(name: String, modifiers: WindowManagerShortcut.Modifiers, key: String, rule: ShortcutClash.Rule? = nil) {
        self.name = name
        self.rule = rule
        self.modifiers = modifiers
        self.key = KanataKeyConverter.convertToKanataKey(key)
    }
}

package enum ShortcutClashFinder {
    /// Known clashes first, in the order the shortcuts were given.
    package static func clashes(
        for shortcuts: [WindowManagerShortcut], macOS: [OwnedShortcut], sentByRules: [OwnedShortcut], hasHyperKey: Bool
    ) -> [ShortcutClash] {
        var known: [ShortcutClash] = []
        var unchecked: [ShortcutClash] = []
        for shortcut in shortcuts {
            guard let key = shortcut.key.map(KanataKeyConverter.convertToKanataKey) else { continue }
            func owners(_ all: [OwnedShortcut]) -> [OwnedShortcut] {
                all.filter { $0.modifiers == shortcut.modifiers && $0.key == key }
            }
            var found = owners(macOS).map { ShortcutClash(shortcut: shortcut, party: .macOS(name: $0.name)) }
            // A rule group that sends it from several keys is one thing to turn off.
            for owner in owners(sentByRules) {
                guard let rule = owner.rule else { continue }
                let clash = ShortcutClash(shortcut: shortcut, party: .keyPathRule(name: owner.name, rule: rule))
                if !found.contains(clash) { found.append(clash) }
            }
            known += found
            if found.isEmpty, hasHyperKey, shortcut.modifiers == [.control, .option, .shift, .command] {
                unchecked.append(ShortcutClash(shortcut: shortcut, party: .unchecked))
            }
        }
        return known + unchecked
    }

    // MARK: What KeyPath's rules send

    package struct RuleOutputs: Equatable, Sendable {
        package var sent: [OwnedShortcut] = []
        package var hasHyperKey = false

        package init() {}
    }

    /// Shortcuts the enabled rules send, and whether any of them is a Hyper key.
    /// `excluding` leaves out the window manager menu itself, which sends every
    /// one of these shortcuts on purpose.
    package static func ruleOutputs(
        collections: [RuleCollection], customRules: [CustomRule], excluding excluded: Set<UUID> = [RuleCollectionIdentifier.windowManagerMenu]
    ) -> RuleOutputs {
        var outputs = RuleOutputs()
        func read(_ name: String, _ rule: ShortcutClash.Rule, _ action: KeyAction, _ behavior: MappingBehavior?, _ extra: [String?]) {
            if action == .hyper { outputs.hasHyperKey = true }
            var words = extra.compactMap(\.self)
            if case let .keystroke(key) = action { words.append(key) }
            if let behavior, let data = try? JSONEncoder().encode(behavior),
               let json = try? JSONSerialization.jsonObject(with: data)
            {
                words += strings(in: json)
            }
            for word in words {
                if word.lowercased() == "hyper" { outputs.hasHyperKey = true }
                if let chord = chord(word) { outputs.sent.append(OwnedShortcut(name: name, modifiers: chord.modifiers, key: chord.key, rule: rule)) }
            }
        }
        for collection in collections where collection.isEnabled && !excluded.contains(collection.id) {
            for mapping in KanataConfiguration.effectiveMappings(for: collection) {
                read(collection.name, .collection(collection.id), mapping.action, mapping.behavior, [mapping.shiftedOutput, mapping.ctrlOutput])
            }
        }
        for rule in customRules where rule.isEnabled {
            read(rule.displayTitle, .custom(rule.id), rule.action, rule.behavior, [rule.shiftedOutput])
        }
        return outputs
    }

    private static func strings(in json: Any) -> [String] {
        switch json {
        case let text as String: [text]
        case let list as [Any]: list.flatMap(strings)
        case let table as [String: Any]: table.keys + table.values.flatMap(strings)
        default: []
        }
    }

    /// "C-A-S-M-h" as modifiers and a key. A plain key is not a shortcut.
    package static func chord(_ output: String) -> (modifiers: WindowManagerShortcut.Modifiers, key: String)? {
        var parts = output.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, let key = parts.popLast(), !key.isEmpty, !key.contains(" ") else { return nil }
        var modifiers: WindowManagerShortcut.Modifiers = []
        for part in parts {
            switch part {
            case "C", "RC": modifiers.insert(.control)
            case "A", "RA", "AG": modifiers.insert(.option)
            case "S", "RS": modifiers.insert(.shift)
            case "M", "RM": modifiers.insert(.command)
            default: return nil
            }
        }
        return (modifiers, key.lowercased())
    }

    // MARK: What macOS has turned on

    /// The `AppleSymbolicHotKeys` table of `com.apple.symbolichotkeys`, as shortcuts.
    /// A key this table names by number and KeyPath has no name for is left out.
    package static func macOSShortcuts(_ hotkeys: [String: Any]) -> [OwnedShortcut] {
        hotkeys.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.compactMap { id in
            guard let entry = hotkeys[id] as? [String: Any], (entry["enabled"] as? NSNumber)?.boolValue == true,
                  let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3,
                  let key = keyNames[parameters[1].intValue]
            else { return nil }
            let flags = parameters[2].intValue
            var modifiers: WindowManagerShortcut.Modifiers = []
            if flags & 0x20000 != 0 { modifiers.insert(.shift) }
            if flags & 0x40000 != 0 { modifiers.insert(.control) }
            if flags & 0x80000 != 0 { modifiers.insert(.option) }
            if flags & 0x100000 != 0 { modifiers.insert(.command) }
            guard !modifiers.isEmpty else { return nil }
            return OwnedShortcut(name: Int(id).flatMap { macOSNames[$0] } ?? "a macOS keyboard shortcut", modifiers: modifiers, key: key)
        }
    }

    /// What System Settings calls each entry. Not localized: these are looked up
    /// by the person in System Settings, and the list there is long.
    private static let macOSNames: [Int: String] = [
        7: "Move focus to the menu bar", 8: "Move focus to the Dock", 9: "Move focus to active or next window",
        10: "Move focus to the window toolbar", 11: "Move focus to the floating window", 12: "Change the way Tab moves focus",
        13: "Turn keyboard access on or off", 27: "Move focus to next window", 28: "Save picture of screen as a file",
        29: "Copy picture of screen to the clipboard", 30: "Save picture of selected area as a file",
        31: "Copy picture of selected area to the clipboard", 32: "Mission Control", 33: "Application windows",
        36: "Show Desktop", 52: "Turn Dock hiding on or off", 57: "Move focus to status menus",
        60: "Select the previous input source", 61: "Select next source in Input menu", 64: "Show Spotlight search",
        65: "Show Finder search window", 79: "Move left a space", 81: "Move right a space", 118: "Switch to Desktop 1",
        119: "Switch to Desktop 2", 120: "Switch to Desktop 3", 121: "Switch to Desktop 4", 160: "Show Launchpad",
        162: "Show Notification Center", 163: "Show Notification Center", 175: "Turn Do Not Disturb on or off",
        184: "Screenshot and recording options", 222: "Turn Stage Manager on or off",
    ]

    /// macOS virtual key codes, as the keys a window manager menu can use.
    private static let keyNames: [Int: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e",
        15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "equal", 25: "9", 26: "7",
        27: "minus", 28: "8", 29: "0", 30: "rightbrace", 31: "o", 32: "u", 33: "leftbrace", 34: "i", 35: "p", 36: "enter",
        37: "l", 38: "j", 39: "apostrophe", 40: "k", 41: "semicolon", 42: "backslash", 43: "comma", 44: "slash", 45: "n",
        46: "m", 47: "dot", 48: "tab", 49: "space", 50: "grave", 51: "backspace", 96: "f5", 97: "f6", 98: "f7", 99: "f3",
        100: "f8", 101: "f9", 103: "f11", 109: "f10", 111: "f12", 115: "home", 116: "pageup", 117: "del", 118: "f4",
        119: "end", 120: "f2", 121: "pagedown", 122: "f1", 123: "left", 124: "right", 125: "down", 126: "up",
    ]
}

package extension WindowManagerShortcut {
    /// Names this shortcut in the choices the person has made about it.
    var chordID: String? {
        key.map { "\(modifiers.rawValue)+\(KanataKeyConverter.convertToKanataKey($0))" }
    }
}
