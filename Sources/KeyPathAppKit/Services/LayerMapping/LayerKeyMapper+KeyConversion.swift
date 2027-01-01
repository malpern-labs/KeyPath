import Foundation
import KeyPathRulesCore

extension LayerKeyMapper {
    // MARK: - Key Name Conversion

    /// The name to give the simulator, which reads the same names as a configuration.
    nonisolated func toSimulatorKeyName(_ tcpName: String) -> String {
        KeyNames.key(tcpName)?.kanata ?? tcpName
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
        KeyNames.key(key)?.isModifier ?? false
    }

    /// One name for a key, to tell whether it passes through unchanged. Left and right modifiers
    /// count as one here, because the simulator may report either.
    nonisolated static func normalizeKeyName(_ key: String) -> String {
        guard let found = KeyNames.key(key) else { return key.lowercased() }
        guard found.isModifier else { return found.event ?? found.kanata }
        return "l" + found.kanata.dropFirst()
    }

    /// Convert Kanata key name to macOS key code
    func kanataKeyToKeyCode(_ kanataKey: String) -> UInt16? {
        KanataKeyCodeMap.keyCode(for: kanataKey)
    }
}
