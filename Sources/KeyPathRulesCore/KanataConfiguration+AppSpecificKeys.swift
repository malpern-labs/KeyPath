import Foundation
import KeyPathCore

/// The keys that app rules use, as saved, each with the virtual keys of its apps.
/// The engine holds an app's virtual key down while that app is in front.
package typealias AppSpecificKeys = [String: [String]]

package extension AppKeyOverride {
    /// Whether this rule is for `key`, whichever of its names either one uses.
    func isForKey(_ key: String) -> Bool {
        KanataKeyConverter.isSameKey(inputKey, key)
    }
}

extension KanataConfiguration {
    // MARK: - App-Specific Key Support

    /// Chooses between an app's rule and what the key does everywhere else. The aliases in
    /// keypath-apps.kbd fall back to the plain key, so they are used only while their app is
    /// in front. That file's format stays as it was, because an existing one is checked byte
    /// for byte and has no other proof that KeyPath wrote it.
    /// - Returns: The alias for the Base layer, and its definition when it needs one.
    static func appRuleOutput(
        for sourceKey: String, normalOutput: String, appSpecificKeys: AppSpecificKeys
    ) -> (output: String, definition: String?)? {
        let identity = KanataKeyConverter.identity(of: sourceKey)
        let names = appSpecificKeys.keys.filter { KanataKeyConverter.identity(of: $0) == identity }.sorted()
        guard let first = names.first else { return nil }
        if names.count == 1, normalOutput == sourceKey { return (appSpecificAliasName(for: first), nil) }
        let cases = names.flatMap { name in
            (appSpecificKeys[name] ?? []).map {
                "((\(KanataKeyword.inputVirtual) \($0))) \(appSpecificAliasName(for: name)) break"
            }
        }
        let alias = appSpecificAliasName(for: first).replacingOccurrences(of: "@kp-", with: "@kp-or-normal-")
        return (alias, "  \(alias.dropFirst()) (switch \(cases.joined(separator: " ")) () \(normalOutput) break)")
    }

    /// Uses the same sanitization as AppConfigGenerator.
    static func appSpecificAliasName(for key: String) -> String {
        let sanitized = key.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }

        guard !sanitized.isEmpty else {
            let hash = key.unicodeScalars.reduce(0) { $0 + Int($1.value) }
            return "@kp-key-\(String(format: "%04x", hash % 65521))"
        }

        if let first = sanitized.first, !first.isLetter {
            return "@kp-key-\(sanitized)"
        }

        return "@kp-\(sanitized)"
    }
}
