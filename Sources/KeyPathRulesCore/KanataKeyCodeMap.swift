import Foundation

/// Key codes and the names the drawn keyboard and the engine's events use. `KeyNames` holds them.
package enum KanataKeyCodeMap {
    package nonisolated static func keyCode(for name: String) -> UInt16? {
        KeyNames.key(name)?.code
    }

    /// The macOS virtual key codes from Right Command through Fn are modifiers.
    package nonisolated static func isModifier(_ name: String) -> Bool {
        guard let code = keyCode(for: name) else { return false }
        return (54 ... 63).contains(code)
    }

    /// Maps CGEvent key codes to the names used by Kanata's events.
    package nonisolated static func overlayName(for keyCode: UInt16) -> String {
        KeyNames.key(code: keyCode)?.event ?? "unknown-\(keyCode)"
    }
}
