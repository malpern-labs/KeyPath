import KeyPathRulesCore
import SwiftUI

extension KeyLabelStyle {
    /// What to draw on this keyboard. Nil leaves each key the way its keyboard prints it.
    func resolved(for layoutID: String) -> KeyLabelStyle? {
        guard self == .automatic else { return self }
        return layoutID == LayoutPreferences.defaultLayoutId ? .text : nil
    }

    /// The other way to print a special key, or nil for a key that has only one.
    func label(for printed: String) -> String? {
        guard let key = Self.keys.first(where: { $0.symbol == printed || $0.words.contains(printed.lowercased()) }) else { return nil }
        return switch self {
        case .automatic: nil
        case .symbols: key.symbol
        case .text: key.words[0]
        }
    }

    private static let keys: [(symbol: String, words: [String])] = [
        ("⌫", ["delete"]), ("↩", ["return"]), ("⏎", ["enter"]), ("⌅", ["enter"]), ("⇥", ["tab"]),
        ("⇪", ["caps lock", "caps"]), ("⇧", ["shift"]),
        ("⌃", ["control", "ctrl"]), ("⌥", ["option", "opt", "alt"]), ("⌘", ["command", "cmd"]),
    ]
}

extension EnvironmentValues {
    /// Set by the keyboard, which knows its layout.
    @Entry var keyLabelStyle: KeyLabelStyle?
}
