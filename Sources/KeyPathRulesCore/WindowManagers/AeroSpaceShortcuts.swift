import Foundation

/// Why a window manager's shortcuts can't be shown, in words for the person.
package struct WindowManagerReadError: LocalizedError, Equatable {
    package let errorDescription: String?
    package init(_ reason: String) {
        errorDescription = reason
    }
}

/// Reads what AeroSpace has loaded, as `aerospace config --get mode --json` reports it:
/// `{"main": {"binding": {"alt-h": "focus left"}}}`. Several commands are one string,
/// joined by `; `, `&&`, `||` or `|`.
package enum AeroSpaceShortcuts {
    package static func read(modes json: String, settings: TOMLDocument?) throws -> [WindowManagerShortcut] {
        struct Mode: Decodable { let binding: [String: String]? }
        guard let modes = try? JSONDecoder().decode([String: Mode].self, from: Data(json.utf8)), let main = modes["main"] else {
            throw WindowManagerReadError(String(localized: "AeroSpace’s list of shortcuts has a form KeyPath doesn’t know."))
        }
        // Another preset moves every shortcut to a different physical key.
        let mapping = settings?["key-mapping"]?.table
        guard ["qwerty", nil].contains(mapping?["preset"]?.string), mapping?["key-notation-to-key-code"]?.table?.isEmpty != false else {
            throw WindowManagerReadError(String(localized: "AeroSpace’s key-mapping setting moves its shortcuts to other keys, which KeyPath can’t follow yet."))
        }
        return (main.binding ?? [:]).sorted { $0.key < $1.key }.map { chord, command in
            let (modifiers, key) = parse(chord: chord)
            let (kind, direction, title) = action(for: command)
            // An empty command only blocks the key, so there is nothing to choose.
            return WindowManagerShortcut(modifiers: modifiers, key: command.isEmpty ? nil : key, kind: kind, direction: direction, title: title)
        }
    }

    private static let keys: [String: String] = {
        var keys = [
            "minus": "minus", "equal": "equal", "leftSquareBracket": "leftbrace", "rightSquareBracket": "rightbrace",
            "backslash": "backslash", "semicolon": "semicolon", "quote": "apostrophe", "comma": "comma", "period": "dot",
            "slash": "slash", "backtick": "grave", "space": "space", "enter": "enter", "backspace": "backspace", "tab": "tab",
            "left": "left", "down": "down", "up": "up", "right": "right", "pageUp": "pageup", "pageDown": "pagedown",
            "home": "home", "end": "end", "forwardDelete": "del",
        ]
        for key in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) + (1 ... 19).map({ "f\($0)" }) {
            keys[key] = key
        }
        return keys
    }()

    private static func parse(chord: String) -> (WindowManagerShortcut.Modifiers, String?) {
        var parts = chord.split(separator: "-").map(String.init)
        guard let last = parts.popLast() else { return ([], nil) }
        var modifiers: WindowManagerShortcut.Modifiers = []
        for part in parts {
            switch part {
            case "alt": modifiers.insert(.option)
            case "ctrl": modifiers.insert(.control)
            case "cmd": modifiers.insert(.command)
            case "shift": modifiers.insert(.shift)
            default: return (modifiers, nil)
            }
        }
        return (modifiers, keys[last])
    }

    private static func action(for command: String) -> WindowManagerShortcut.Action {
        let separators = CharacterSet(charactersIn: ";|&")
        let steps = command.components(separatedBy: separators).map(words).filter { !$0.isEmpty }
        if steps.count == 1, let action = action(for: steps[0]) { return action }
        // The usual way to send a window and go with it.
        if steps.count == 2, steps[0].first == "move-node-to-workspace", steps[1].first == "workspace",
           let sent = argument(of: steps[0]), sent == argument(of: steps[1])
        {
            return WindowManagerShortcut.sendToWorkspace(sent, following: true)
        }
        return (.other, nil, command)
    }

    private static func words(_ command: String) -> [String] {
        command.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
    }

    /// The one argument that isn't an option, or nil when it isn't clear which that is.
    private static func argument(of words: [String]) -> String? {
        let arguments = words.dropFirst().filter { !$0.hasPrefix("--") }
        return arguments.count == 1 ? arguments.first : nil
    }

    private static func action(for words: [String]) -> WindowManagerShortcut.Action? {
        let last = words.last ?? ""
        let direction = WindowManagerShortcut.Direction(rawValue: last)
        switch words[0] {
        case "focus": return direction.map(WindowManagerShortcut.focus)
        case "move": return direction.map(WindowManagerShortcut.move)
        case "workspace": return argument(of: words).map(WindowManagerShortcut.goToWorkspace)
        case "workspace-back-and-forth": return WindowManagerShortcut.lastWorkspace
        case "move-node-to-workspace":
            return argument(of: words).map {
                WindowManagerShortcut.sendToWorkspace($0, following: words.contains("--focus-follows-window"))
            }
        case "resize":
            guard words.contains("smart"), last.count > 1 else { return (.resize, nil, words.joined(separator: " ")) }
            if last.hasPrefix("-") { return WindowManagerShortcut.shrink }
            if last.hasPrefix("+") { return WindowManagerShortcut.grow }
            return (.resize, nil, words.joined(separator: " "))
        case "fullscreen": return WindowManagerShortcut.fullScreen
        case "layout":
            let choices = Set(words.dropFirst())
            if choices == ["floating", "tiling"] { return WindowManagerShortcut.float }
            if choices == ["tiles", "horizontal", "vertical"] { return (.layout, nil, String(localized: "Tiles")) }
            if choices == ["accordion", "horizontal", "vertical"] { return (.layout, nil, String(localized: "Accordion")) }
            return (.layout, nil, words.joined(separator: " "))
        default: return nil
        }
    }
}
