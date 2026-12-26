import Foundation

/// Spaceman's shortcuts. Its settings file holds changes only, so the built-in ones
/// come from Spaceman's own source (`src/shortcuts.rs`, `src/hotkeys.rs`) for `builtInVersion`.
package enum SpacemanShortcuts {
    package static let builtInVersion = "0.3.11"

    private typealias Modifiers = WindowManagerShortcut.Modifiers
    private struct Chord: Hashable {
        var modifiers: Modifiers
        var key: String
    }

    private static let builtIn: [(command: String, shift: Bool, key: String)] = [
        ("back-and-forth", false, "tab"), ("move-workspace next", true, "tab"),
        ("focus next", false, "`"), ("focus prev", true, "`"),
        ("focus left", false, "h"), ("focus down", false, "j"), ("focus up", false, "k"), ("focus right", false, "l"),
        ("move-direction left", true, "h"), ("move-direction down", true, "j"),
        ("move-direction up", true, "k"), ("move-direction right", true, "l"),
        ("layout", false, "/"), ("resize shrink", false, "-"), ("resize grow", false, "="),
        ("float", true, "space"), ("fullscreen", true, "f"),
    ]

    /// A missing file is Spaceman's normal first state, so its built-in shortcuts are the real ones.
    package static func read(settings: TOMLDocument?) throws -> [WindowManagerShortcut] {
        if let line = settings?.unreadableLines.first {
            throw WindowManagerReadError(String(localized: "Line \(line) of Spaceman’s settings file isn’t something KeyPath can read."))
        }
        let shortcuts = settings?["shortcuts"]?.table ?? [:]
        let unknown = Set(shortcuts.keys).subtracting(["defaults", "modifier", "option_click_keep_visible", "bindings"])
        if let name = unknown.min() {
            throw WindowManagerReadError(String(localized: "KeyPath doesn’t know the Spaceman setting “shortcuts.\(name)”."))
        }

        var commands: [Chord: String] = [:]
        for (source, value) in shortcuts["bindings"]?.table ?? [:] {
            guard let command = value.string, let chord = chord(source), commands[chord] == nil else {
                throw WindowManagerReadError(String(localized: "KeyPath can’t read the Spaceman shortcut “\(source)”."))
            }
            commands[chord] = command
        }

        if shortcuts["defaults"]?.bool != false {
            var base: Modifiers = .option
            if let source = shortcuts["modifier"] {
                guard let parsed = source.string.flatMap(modifiers), !parsed.isEmpty, !parsed.contains(.shift) else {
                    throw WindowManagerReadError(String(localized: "KeyPath can’t read Spaceman’s modifier setting."))
                }
                base = parsed
            }
            /// A chord the person bound, even to "none", is no longer a built-in one.
            func add(_ command: String, _ modifiers: Modifiers, _ key: String) {
                let chord = Chord(modifiers: modifiers, key: key)
                if commands[chord] == nil { commands[chord] = command }
            }
            // A named workspace takes its letter from the built-in actions.
            for name in namedWorkspaces(in: settings) {
                add("switch \(name)", base, name.lowercased())
                add("move \(name)", base.union(.shift), name.lowercased())
            }
            for number in 1 ... 10 {
                add("switch \(number)", base, "\(number % 10)")
                add("move \(number)", base.union(.shift), "\(number % 10)")
            }
            for item in builtIn {
                add(item.command, item.shift ? base.union(.shift) : base, item.key)
            }
            if settings?["labs", "scratchpad"]?.bool == true {
                add("scratchpad", .option, "\\")
                add("scratchpad (move window)", [.option, .shift], "\\")
            }
        }

        return commands.filter { $0.value != "none" }.map { chord, command in
            WindowManagerShortcut(modifiers: chord.modifiers, key: keys[chord.key], action: action(for: command))
        }.sorted { ($0.key ?? "", $0.modifiers.rawValue) < ($1.key ?? "", $1.modifiers.rawValue) }
    }

    /// Spaceman has a lettered workspace once something is placed there.
    private static func namedWorkspaces(in settings: TOMLDocument?) -> Set<String> {
        let placed = (settings?["workspaces"]?.array ?? []).compactMap { $0.table?["workspace"]?.string }
        let routed = (settings?["rules"]?.array ?? []).filter { $0.table?["action"]?.string == "route" }
            .compactMap { $0.table?["workspace"]?.string }
        return Set((placed + routed).map { $0.uppercased() }.filter { $0.count == 1 && $0.first?.isASCII == true && $0.first?.isLetter == true })
    }

    // MARK: Chords

    /// Every key Spaceman accepts by name, and KeyPath's name for it. Nil means the menu can't use it.
    private static let keys: [String: String] = {
        var keys = [
            "-": "minus", "=": "equal", "[": "leftbrace", "]": "rightbrace", "\\": "backslash", ";": "semicolon",
            "'": "apostrophe", "`": "grave", ",": "comma", ".": "dot", "/": "slash",
            "space": "space", "return": "enter", "tab": "tab", "backspace": "backspace", "forwarddelete": "del", "escape": "esc",
            "left": "left", "down": "down", "up": "up", "right": "right",
            "home": "home", "end": "end", "pageup": "pageup", "pagedown": "pagedown",
        ]
        for key in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) + (1 ... 12).map({ "f\($0)" }) {
            keys[key] = key
        }
        return keys
    }()

    private static let otherNames = ["enter": "return", "delete": "backspace", "esc": "escape"]

    private static func modifiers(_ source: String) -> Modifiers? {
        var result: Modifiers = []
        for part in source.lowercased().filter({ !$0.isWhitespace }).split(separator: "+", omittingEmptySubsequences: false) {
            switch part {
            case "alt", "opt", "option": result.insert(.option)
            case "cmd", "command": result.insert(.command)
            case "ctrl", "control": result.insert(.control)
            case "shift": result.insert(.shift)
            default: return nil
            }
        }
        return result
    }

    private static func chord(_ source: String) -> Chord? {
        let text = source.lowercased().filter { !$0.isWhitespace }
        let (prefix, key): (String, String)
        if text.hasSuffix("++") {
            (prefix, key) = (String(text.dropLast(2)), "+")
        } else {
            guard let plus = text.lastIndex(of: "+") else { return nil }
            (prefix, key) = (String(text[..<plus]), String(text[text.index(after: plus)...]))
        }
        guard let modifiers = modifiers(prefix), !modifiers.subtracting(.shift).isEmpty else { return nil }
        let name = otherNames[key] ?? key
        guard keys[name] != nil || name.count == 1 else { return nil }
        return Chord(modifiers: modifiers, key: name)
    }

    // MARK: Commands

    private static func action(for command: String) -> WindowManagerShortcut.Action {
        let words = command.split(separator: " ").map(String.init)
        let argument = words.dropFirst().first
        let direction = argument.flatMap(WindowManagerShortcut.Direction.init)
        switch (words.first, argument) {
        case let ("switch", workspace?): return WindowManagerShortcut.goToWorkspace(workspace)
        // Spaceman's own name for it.
        case ("move-workspace", nil), ("move-workspace", "next"):
            return .init(.other, String(localized: "Move workspace to next display"), shortName: String(localized: "Display"))
        case ("back-and-forth", _): return WindowManagerShortcut.lastWorkspace
        case let ("move", workspace?): return WindowManagerShortcut.sendToWorkspace(workspace, following: words.contains("--follow"))
        case ("move-direction", _?):
            if let direction { return WindowManagerShortcut.move(direction) }
        case ("focus", "next"): return WindowManagerShortcut.focusNext
        case ("focus", "prev"): return WindowManagerShortcut.focusPrevious
        case ("focus", _?):
            if let direction { return WindowManagerShortcut.focus(direction) }
        case ("resize", "shrink"): return WindowManagerShortcut.shrink
        case ("resize", "grow"): return WindowManagerShortcut.grow
        case ("resize", _): return .init(.resize, command)
        case ("layout", _): return .init(.layout, String(localized: "Switch direction"))
        case ("float", _): return WindowManagerShortcut.float
        case ("fullscreen", _): return WindowManagerShortcut.fullScreen
        default: break
        }
        return .init(.other, command)
    }
}
