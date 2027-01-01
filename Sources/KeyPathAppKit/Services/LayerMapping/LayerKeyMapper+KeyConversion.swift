import Foundation
import KeyPathRulesCore

extension LayerKeyMapper {
    // MARK: - Key Name Conversion

    /// Convert TCP key name (from OverlayKeyboardView.keyCodeToKanataName) to simulator-compatible name
    /// The simulator uses abbreviated names like "min" instead of "minus"
    nonisolated func toSimulatorKeyName(_ tcpName: String) -> String {
        switch tcpName.lowercased() {
        // Punctuation keys use abbreviated names in simulator
        case "minus": "min"
        case "equal": "eql"
        case "grave": "grv"
        case "backslash": "bksl"
        case "leftbrace": "lbrc"
        case "rightbrace": "rbrc"
        case "semicolon": "scln"
        case "apostrophe": "apos"
        case "comma", ",": "comm"
        case "dot": "."
        case "slash": "/"
        // Typed characters, as rule inputs store them (Mission Control's ",")
        case "-": "min"
        case "=": "eql"
        case "`": "grv"
        case "\\": "bksl"
        case "[": "lbrc"
        case "]": "rbrc"
        case ";": "scln"
        case "'": "apos"
        // Modifiers
        case "leftshift": "lsft"
        case "rightshift": "rsft"
        case "leftmeta": "lmet"
        case "rightmeta": "rmet"
        case "leftalt": "lalt"
        case "rightalt": "ralt"
        case "leftctrl": "lctl"
        case "rightctrl": "rctl"
        case "capslock": "caps"
        // Special keys
        case "backspace": "bspc"
        case "enter": "ret"
        case "space": "spc"
        case "escape": "esc"
        default:
            tcpName
        }
    }

    /// A key's label on the drawn keyboard: `KeyDisplayFormatter`'s, except where the key's own place
    /// says enough (Space) or the key is not on its list.
    func kanataKeyToDisplayLabel(_ kanataKey: String) -> String {
        let key = kanataKey.lowercased()
        if let symbol = KeyDisplayFormatter.symbol(for: key), symbol != KeyDisplayFormatter.symbol(for: "spc") { return symbol }
        switch key {
        case "space", "spc", "sp": return ""
        // Media / system keys (macOS function row)
        case "brdn": return "☀-"
        case "brup": return "☀+"
        case "mission_control": return "Mission Control"
        case "launchpad": return "Launchpad"
        case "prev": return "⏮"
        case "next": return "⏭"
        case "pp": return "⏯"
        case "mute": return "🔇"
        case "vold": return "🔉"
        case "volu": return "🔊"
        default:
            // Raw Kanata HID codes (k###) are unmapped system keys — show as "Key ###"
            if key.hasPrefix("k"), let code = Int(key.dropFirst()) { return "Key \(code)" }
            return KeyDisplayFormatter.format(kanataKey)
        }
    }

    /// Check if a key is a modifier (canonical kanata names)
    func isModifier(_ key: String) -> Bool {
        switch key.lowercased() {
        case "lsft", "rsft", "lctl", "rctl", "lalt", "ralt", "lmet", "rmet":
            true
        default:
            false
        }
    }

    /// Normalize key names to canonical form for transparent key detection.
    /// Maps aliases to their base key names. The simulator outputs canonical
    /// names (lmet, left, etc.) but some UI surfaces use Unicode glyphs.
    nonisolated static func normalizeKeyName(_ key: String) -> String {
        switch key.lowercased() {
        // Common UI glyphs (e.g., simulator / keycap UI)
        case "␠", "␣": "space"
        case "⏎": "enter"
        case "␈": "backspace"
        case "⭾": "tab"
        case "−": "minus"
        // Modifier aliases
        case "lmet", "rmet", "cmd", "lcmd", "command", "meta": "lmet"
        case "lalt", "ralt", "opt", "option": "lalt"
        case "lsft", "rsft", "lshift", "rshift", "shift": "lsft"
        case "lctl", "rctl", "lctrl", "rctrl", "ctrl", "control": "lctl"
        // Special keys
        case "ret", "return": "enter"
        case "bspc": "backspace"
        case "spc", "sp": "space"
        case "esc": "escape"
        case "caps": "capslock"
        case "del": "delete"
        // Punctuation aliases (simulator abbreviations)
        case "grv", "grave": "grave"
        case "min", "minus": "minus"
        case "eql", "equal": "equal"
        case "lbrc", "leftbrace", "lbrack", "leftbracket": "leftbrace"
        case "rbrc", "rightbrace", "rbrack", "rightbracket": "rightbrace"
        case "bksl", "backslash": "backslash"
        case "scln", "semicolon": "semicolon"
        case "apos", "apostrophe", "quote": "apostrophe"
        case "comm", "comma", ",": "comma"
        case "dot", "period", ".": "dot"
        case "slash", "slsh", "/": "slash"
        default:
            key.lowercased()
        }
    }

    /// Convert Kanata key name to macOS key code
    func kanataKeyToKeyCode(_ kanataKey: String) -> UInt16? {
        // As written first: normalizing turns right modifiers into left ones.
        KanataKeyCodeMap.keyCode(for: kanataKey) ?? KanataKeyCodeMap.keyCode(for: Self.normalizeKeyName(kanataKey))
    }
}
