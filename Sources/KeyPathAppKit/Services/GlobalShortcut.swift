import Carbon
import KeyPathRulesCore
import SwiftUI

/// What KeyPath's shortcuts do from any app. The raw value names the saved keys.
enum GlobalHotkeyAction: String, CaseIterable {
    case toggleOverlay, resetOverlay, toggleDrawer

    var title: String {
        switch self {
        case .toggleOverlay: String(localized: "Toggle Overlay")
        case .resetOverlay: String(localized: "Center Overlay")
        case .toggleDrawer: String(localized: "Toggle Inspector")
        }
    }

    var usual: GlobalShortcut {
        switch self {
        case .toggleOverlay: GlobalShortcut(keyCode: 40, modifiers: [.option, .command])
        case .resetOverlay: GlobalShortcut(keyCode: 37, modifiers: [.option, .command])
        // Not D: Option-Command-D hides the Dock.
        case .toggleDrawer: GlobalShortcut(keyCode: 34, modifiers: [.option, .command])
        }
    }
}

/// A key with its modifiers, saved as text such as `option+command+k`.
struct GlobalShortcut: Equatable {
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags

    private typealias Kind = (flag: NSEvent.ModifierFlags, name: String, symbol: String, carbon: Int, menu: SwiftUI.EventModifiers, rule: String)
    private static let kinds: [Kind] = [
        (.control, "control", "⌃", controlKey, .control, "C-"), (.option, "option", "⌥", optionKey, .option, "A-"),
        (.shift, "shift", "⇧", shiftKey, .shift, "S-"), (.command, "command", "⌘", cmdKey, .command, "M-"),
    ]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command])
    }

    init?(text: String) {
        var parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.popLast(), let code = KanataKeyCodeMap.keyCode(for: key) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            guard let kind = Self.kinds.first(where: { $0.name == part }) else { return nil }
            flags.insert(kind.flag)
        }
        self.init(keyCode: code, modifiers: flags)
    }

    private var used: [Kind] {
        Self.kinds.filter { modifiers.contains($0.flag) }
    }

    private var keyName: String {
        KanataKeyCodeMap.overlayName(for: keyCode)
    }

    var text: String {
        (used.map(\.name) + [keyName]).joined(separator: "+")
    }

    /// Why these keys can't be a global shortcut, if they can't.
    var problem: String? {
        guard KanataKeyCodeMap.keyCode(for: keyName) == keyCode, !KanataKeyCodeMap.isModifier(keyName) else {
            return String(localized: "KeyPath can't use that key.")
        }
        if isFunctionKey { return nil }
        // One modifier alone belongs to apps: ⌘C has to keep copying.
        guard used.count >= 2, modifiers.contains(.command) || modifiers.contains(.control) else {
            return String(localized: "Use two or more modifiers, including ⌘ or ⌃, so your apps keep their own shortcuts.")
        }
        return nil
    }

    private var isFunctionKey: Bool {
        keyName.first == "f" && Int(keyName.dropFirst()) != nil
    }

    // MARK: - Showing it

    /// The key as the current keyboard language prints it.
    @MainActor var symbols: [String] {
        used.map(\.symbol) + [keyLabel]
    }

    @MainActor private var keyLabel: String {
        let named = ["space": String(localized: "Space"), "enter": "↩", "tab": "⇥", "backspace": "⌫", "delete": "⌦", "esc": "⎋",
                     "left": "←", "right": "→", "up": "↑", "down": "↓", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟"]
        return named[keyName] ?? (isFunctionKey ? keyName : SystemKeyLabelProvider.shared.currentLabels[keyCode] ?? keyName).uppercased()
    }

    @MainActor var label: String {
        symbols.joined()
    }

    /// For VoiceOver, which reads some of the symbols poorly.
    @MainActor var spoken: String {
        (used.map(\.name.capitalized) + [keyLabel.count == 1 && keyLabel.first!.isLetter ? keyLabel : keyName.capitalized]).joined(separator: " ")
    }

    /// The same keys beside a menu command. Menus take a character, not a key.
    @MainActor var menuShortcut: KeyboardShortcut? {
        guard let character = SystemKeyLabelProvider.shared.currentLabels[keyCode]?.lowercased().first, !isFunctionKey else { return nil }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: used.reduce(into: SwiftUI.EventModifiers()) { $0.insert($1.menu) })
    }

    // MARK: - Who else uses it

    var carbonModifiers: UInt32 {
        UInt32(used.reduce(0) { $0 | $1.carbon })
    }

    /// macOS marks function and arrow keys with an extra bit; on other keys it means the Globe key.
    func isUsed(bySystem entries: [[String: Any]]) -> Bool {
        let globe = 0x20000
        let marksItself = isFunctionKey || (115 ... 126).contains(keyCode)
        return entries.contains { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  entry[kHISymbolicHotKeyCode as String] as? Int == Int(keyCode),
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            return (marksItself ? modifiers & ~globe : modifiers) == Int(carbonModifiers)
        }
    }

    /// Whether the key bindings send exactly these keys, such as `A-M-k`.
    func isSent(byConfiguration text: String) -> Bool {
        let wanted = Set(used.map(\.rule))
        return text.split(whereSeparator: { $0.isWhitespace || "()\"".contains($0) }).contains { token in
            var rest = token
            var found: Set<String> = []
            while let kind = Self.kinds.first(where: { rest.hasPrefix($0.rule) }) {
                found.insert(kind.rule)
                rest = rest.dropFirst(kind.rule.count)
            }
            return !found.isEmpty && found == wanted && KanataKeyCodeMap.keyCode(for: String(rest)) == keyCode
        }
    }
}
