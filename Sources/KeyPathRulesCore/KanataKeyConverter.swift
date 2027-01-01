import Foundation
import KeyPathCore

// MARK: - Key Conversion Utilities

/// Utility class for converting keys between KeyPath and Kanata formats
public enum KanataKeyConverter {
    /// Convert KeyPath key to Kanata key format for use inside macros
    /// Inside macros, chord syntax like M-right requires UPPERCASE modifier prefixes
    /// This method preserves the case of modifier prefixes (M-, A-, C-, S-)
    public static func convertToKanataKeyForMacro(_ input: String) -> String {
        // Known modifier prefixes that must remain uppercase in macro context
        // Order matters - check longer prefixes first
        let modifierPrefixes = ["M-S-", "C-S-", "A-S-", "M-", "A-", "C-", "S-"]
        let uppercasedInput = input.uppercased()

        for prefix in modifierPrefixes {
            if uppercasedInput.hasPrefix(prefix) {
                // Preserve canonical uppercase prefix, convert base key
                let baseKey = String(input.dropFirst(prefix.count))
                let convertedBase = convertToKanataKey(baseKey)
                return prefix + convertedBase
            }
        }

        // No modifier prefix - use standard conversion
        return convertToKanataKey(input)
    }

    /// Simultaneous inputs use space-separated key tokens. A spelled-out
    /// single key such as "left shift" still occupies one normal key slot.
    package static func chordKeys(in input: String) -> [String]? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeyNames.key(trimmed) == nil else { return nil }
        let keys = trimmed.split(separator: " ").map(String.init)
        return keys.count > 1 ? keys : nil
    }

    /// Convert KeyPath input key to Kanata key format
    public static func convertToKanataKey(_ input: String) -> String {
        if let known = knownKanataKey(input) { return known }
        // Unknown key name - log warning and return as-is to avoid silent breakage.
        // The downstream CLI validation (kanata --check) will catch this before save.
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = modifierPrefix(of: trimmed) {
            return prefix + convertToKanataKey(String(trimmed.dropFirst(prefix.count)))
        }
        AppLogger.shared.warnUnlessQuietTest(
            "⚠️ [KanataKeyConverter] Unknown key name '\(trimmed)' - may not be valid kanata key",
            file: #file,
            function: #function,
            line: #line
        )
        return trimmed.lowercased()
    }

    private static func modifierPrefix(of key: String) -> String? {
        let uppercased = key.uppercased()
        return ["M-S-", "C-S-", "A-S-", "M-", "A-", "C-", "S-"].first { uppercased.hasPrefix($0) }
    }

    /// The Kanata name, or nil for a name that is not known. It never logs, so it is
    /// safe for keys as they are pressed.
    package static func knownKanataKey(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()

        // Action keywords used throughout rule collections and behavior rendering.
        // Keep these as-is so they don't fall through to unknown-key warnings.
        if lowercased == "hyper" || lowercased == "meh" {
            return lowercased
        }

        // Canonicalize modified keys (e.g. M-right, A-bspc) to a stable uppercase prefix.
        // This prevents false "unknown key" warnings for valid modified actions.
        if let prefix = modifierPrefix(of: trimmed) {
            return knownKanataKey(String(trimmed.dropFirst(prefix.count))).map { prefix + $0 }
        }

        if let key = KeyNames.key(lowercased) { return key.kanata }

        // Any other single character is a key on some keyboard.
        if lowercased.count == 1 { return lowercased }

        // For tokens that would break Kanata syntax, replace parens explicitly
        if lowercased.contains("(") { return "lpar" }
        if lowercased.contains(")") { return "rpar" }
        return nil
    }

    /// Convert KeyPath output sequence to Kanata output format
    public static func convertToKanataSequence(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)

        // Already a Kanata S-expression (e.g., "(layer-while-held nav)", "(multi ...)") — pass through unchanged
        if trimmed.hasPrefix("("), trimmed.hasSuffix(")") {
            return trimmed
        }

        // "volume up" is a key, not two.
        if trimmed.contains(" "), let key = KeyNames.key(trimmed) { return key.kanata }

        // Split on any whitespace
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }

        // No tokens -> nothing to emit (avoid indexing empty array)
        if tokens.isEmpty {
            return ""
        }

        // Multiple whitespace-separated tokens are a sequence to type in order
        // (a chord arrives as one token with modifier prefixes, "M-S-C-4"). A
        // bare list "(mute M-S-C-4)" is not Kanata; a macro is.
        if tokens.count > 1 {
            // Use convertToKanataKeyForMacro to preserve uppercase modifier prefixes
            let kanataKeys = tokens.map { convertToKanataKeyForMacro($0) }
            return "(macro \(kanataKeys.joined(separator: " ")))"
        }

        // Single token - check if it's a text sequence to type (e.g., "123", "hello")
        let singleToken = tokens[0]

        // If it's a multi-character string that looks like text to type (not a key name)
        // Convert to macro for typing each character
        if singleToken.count > 1, shouldConvertToMacro(singleToken) {
            // Split into individual characters and convert each to a key
            let characters = Array(singleToken)
            let keys = characters.map { String($0) }
            return "(macro \(keys.joined(separator: " ")))"
        }

        // Single key: use convertToKanataKeyForMacro to preserve uppercase modifier prefixes
        // (e.g., A-right, M-left, M-S-g) which are valid in both macro and deflayer contexts
        return convertToKanataKeyForMacro(singleToken)
    }

    /// Determine if a string should be converted to a macro (typed character by character)
    /// vs treated as a single key name like "escape" or "tab"
    private static func shouldConvertToMacro(_ token: String) -> Bool {
        // Check for Kanata modifier prefixes (e.g., A-right, M-left, C-S-a)
        // These should NOT be converted to macros - they are valid Kanata modified key outputs
        let modifierPattern = #"^(A-|M-|C-|S-|RA-|RM-|RC-|RS-|AG-)+"#
        if let regex = try? NSRegularExpression(pattern: modifierPattern, options: .caseInsensitive) {
            let range = NSRange(token.startIndex..., in: token)
            if regex.firstMatch(in: token, options: [], range: range) != nil {
                return false
            }
        }

        // A name KeyPath offers in its key lists is that key, whether or not the engine spells it so.
        let name = token.lowercased()
        let key = KeyNames.key(name)
        if let key, name == key.typed || name == key.kanata { return false }

        // Kanata decides what else is a key. A name it knows (`f21`, `calc`) is
        // emitted as a key, so admission can refuse it with a reason if the
        // backend cannot send it, rather than typing its letters. Only a word
        // Kanata does not know is text to type.
        if let known = BackendCapabilityProfile.shared.knowsKey(token) {
            return !known
        }
        return key == nil && !["mission_control", "launchpad"].contains(name)
    }
}

public extension CustomRule {
    /// Whether this rule is for `key`. One key has several names ("ralt", "rightalt"), and a rule
    /// saved under one is the same rule under the other.
    func isForKey(_ key: String) -> Bool {
        KanataKeyConverter.isSameKey(input, key)
    }
}

public extension KanataKeyConverter {
    static func isSameKey(_ a: String, _ b: String) -> Bool {
        a.caseInsensitiveCompare(b) == .orderedSame || identity(of: a) == identity(of: b)
    }

    /// One name for a key or chord, however it was saved. Keys pressed together have no
    /// order. "g g" is not "g", so a repeated key counts each time.
    package static func identity(of input: String) -> String {
        guard let keys = chordKeys(in: input) else { return SequenceDefinition.sourceKey(input) }
        return keys.map(SequenceDefinition.sourceKey).sorted().joined(separator: " ")
    }
}
