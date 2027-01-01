import Foundation
import KeyPathRulesCore

/// Unified formatter for converting kanata key names to display symbols.
///
/// Consolidates duplicate key formatting logic from:
/// - MapperViewModel.formatKeyForDisplay
/// - KeyboardVisualizationViewModel.singleKeyDisplayLabel
///
/// ## Usage
/// ```swift
/// let symbol = KeyDisplayFormatter.symbol(for: "leftmeta") // "⌘"
/// let display = KeyDisplayFormatter.format("lctl") // "⌃"
/// ```
public enum KeyDisplayFormatter {
    /// Format a key name with its Mac symbol
    static func nameWithSymbol(_ key: String) -> String {
        let keySymbols: [String: String] = [
            "caps": "⇪ Caps Lock",
            "leader": "Leader",
            "lmet": "⌘ Command",
            "rmet": "⌘ Command",
            "lalt": "⌥ Option",
            "ralt": String(localized: "⌥ Right Option"),
            "lctl": "⌃ Control",
            "rctl": String(localized: "⌃ Right Control"),
            "grv": String(localized: "Backtick"),
            "lsft": "⇧ Shift",
            "rsft": "⇧ Shift",
            "esc": "⎋ Escape",
            "tab": "⇥ Tab",
            "ret": "↩ Return",
            "spc": "␣ Space",
            "bspc": "⌫ Delete",
            "del": "⌦ Forward Delete",
        ]
        return keySymbols[KeyNames.key(key)?.kanata ?? key.lowercased()] ?? key.capitalized
    }

    static let capsWordGlyph = "⇪W"

    // MARK: - Primary Symbols

    /// What is not one key, or not on a Mac's keyboard.
    private static let otherSymbols = [
        "hyper": "✦",
        "meh": "◆",
        "⎵": "⎵",
        "←": "←",
        "→": "→",
        "↑": "↑",
        "↓": "↓"
    ]

    private static func knownSymbol(_ key: String) -> String? {
        guard let symbol = KeyNames.key(key)?.symbol else { return otherSymbols[key] }
        // "a" and ";" are their own labels.
        return key.count == 1 && symbol.lowercased() == key ? nil : symbol
    }

    /// The symbol and a short word, for a rule's small key labels: "⌘ Cmd", "⌘C".
    static func shortNameWithSymbol(_ key: String) -> String {
        if let name = shortName(key) { return name }
        for (prefix, symbol) in [("M-", "⌘"), ("C-", "⌃"), ("A-", "⌥"), ("S-", "⇧")] where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            return symbol + (shortName(rest) ?? (rest.count == 1 ? rest.uppercased() : rest))
        }
        return key.count == 1 ? key.uppercased() : key
    }

    private static func shortName(_ key: String) -> String? {
        switch KeyNames.key(key)?.kanata ?? key.lowercased() {
        case "spc": "␣ Space"
        case "caps": "⇪ Caps"
        case "caps-word": "⇪ Caps Word"
        case "tab": "⇥ Tab"
        case "ret": "↩ Return"
        case "bspc": "⌫ Delete"
        case "del": "⌦ Fwd Del"
        case "esc": "⎋ Escape"
        case "lmet", "rmet": "⌘ Cmd"
        case "lalt", "ralt": "⌥ Opt"
        case "lctl", "rctl": "⌃ Ctrl"
        case "lsft", "rsft": "⇧ Shift"
        case "hyper": "✦ Hyper"
        case "meh": "◆ Meh"
        default: nil
        }
    }

    /// On a small key beside others, where Space needs a mark that is not a bracket and the right Shift says which it is.
    static func smallKeycap(_ key: String) -> String? {
        switch KeyNames.key(key)?.kanata {
        case "spc": "␣"
        case "rsft": "⇧R"
        default: symbol(for: key)
        }
    }

    // MARK: - Public API

    /// Get the display symbol for a kanata key name.
    ///
    /// - Parameter key: The kanata key name (e.g., "leftmeta", "lctl", "a")
    /// - Returns: The display symbol if found in the mapping, nil otherwise
    public static func symbol(for key: String) -> String? {
        knownSymbol(key.lowercased())
    }

    /// Format a kanata key name for display.
    ///
    /// - Parameter key: The kanata key name
    /// - Returns: The display symbol if mapped, or the key uppercased for letters,
    ///            or the key itself for other characters
    public static func format(_ key: String) -> String {
        let normalized = key.lowercased().trimmingCharacters(in: .whitespaces)

        // Check symbol map first
        if let symbol = knownSymbol(normalized) {
            return symbol
        }

        // Single letters -> uppercase
        if normalized.count == 1, let char = normalized.first, char.isLetter {
            return normalized.uppercased()
        }

        // Single digits -> as-is
        if normalized.count == 1, let char = normalized.first, char.isNumber {
            return normalized
        }

        // Fallback: uppercase the key
        return key.uppercased()
    }

    /// Format a kanata output sequence for compact UI display.
    ///
    /// Examples:
    /// - `M-right` -> `⌘→`
    /// - `C-S-a` -> `⌃⇧A`
    /// - `up ret` -> `↑ ↩`
    public static func formatSequence(_ output: String) -> String {
        output
            .split(whereSeparator: \.isWhitespace)
            .map { formatSequenceToken(String($0)) }
            .joined(separator: " ")
    }

    /// Format a key output for tap-hold display labels.
    ///
    /// - Parameter output: The output key string (may contain multiple keys)
    /// - Returns: The display label, or nil if empty/unmappable
    public static func tapHoldLabel(for output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized = trimmed.lowercased()
        if normalized == "caps-word" { return capsWordGlyph }

        // Handle multi-key outputs (modifier combos)
        let parts = normalized
            .split(whereSeparator: { $0 == " " || $0 == "+" })
            .map(String.init)

        if parts.count > 1 {
            // Check for Hyper (Ctrl+Cmd+Alt+Shift)
            let partSet = Set(parts)
            let hyperSet: Set = ["lctl", "lmet", "lalt", "lsft"]
            let mehSet: Set = ["lctl", "lalt", "lsft"]

            if partSet.isSuperset(of: hyperSet) { return "✦" }
            if partSet.isSuperset(of: mehSet) { return "◆" }

            // Build label from parts
            let labels = parts.compactMap { singleKeyLabel($0) }
            return labels.isEmpty ? nil : labels.joined()
        }

        return singleKeyLabel(normalized)
    }

    /// Get display label for a single key.
    ///
    /// - Parameter key: The normalized (lowercased) key name
    /// - Returns: The display label, or nil for space/empty
    private static func singleKeyLabel(_ key: String) -> String? {
        // Special case: space returns empty (no label needed)
        if key == "space" || key == "spc" || key == "sp" {
            return ""
        }

        if let symbol = knownSymbol(key) {
            return symbol
        }

        // Single letter -> uppercase
        if key.count == 1, let char = key.first, char.isLetter {
            return key.uppercased()
        }

        // Single digit -> as-is
        if key.count == 1, let char = key.first, char.isNumber {
            return key
        }

        // Unknown key -> return as-is if non-empty
        return key.isEmpty ? nil : key
    }

    private static func formatSequenceToken(_ token: String) -> String {
        let compositePrefixes: [(String, String)] = [
            ("C-M-A-S-", "⌃⌘⌥⇧"),
            ("C-M-S-", "⌃⌘⇧"),
            ("C-A-S-", "⌃⌥⇧"),
            ("M-A-S-", "⌘⌥⇧"),
            ("C-M-A-", "⌃⌘⌥"),
            ("M-S-", "⌘⇧"),
            ("C-S-", "⌃⇧"),
            ("A-S-", "⌥⇧"),
            ("C-M-", "⌃⌘"),
            ("C-A-", "⌃⌥"),
            ("M-A-", "⌘⌥")
        ]

        for (prefix, symbols) in compositePrefixes where token.hasPrefix(prefix) {
            let remainder = String(token.dropFirst(prefix.count))
            return symbols + formatSequenceToken(remainder)
        }

        let singlePrefixes: [(String, String)] = [
            ("M-", "⌘"),
            ("A-", "⌥"),
            ("C-", "⌃"),
            ("S-", "⇧")
        ]

        for (prefix, symbol) in singlePrefixes where token.hasPrefix(prefix) {
            let remainder = String(token.dropFirst(prefix.count))
            return symbol + formatSequenceToken(remainder)
        }

        return format(token)
    }
}
