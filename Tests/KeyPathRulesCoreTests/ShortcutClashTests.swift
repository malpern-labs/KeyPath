import Foundation
@testable import KeyPathRulesCore
import Testing

struct ShortcutClashTests {
    private static let hyper: WindowManagerShortcut.Modifiers = [.control, .option, .shift, .command]
    private static let sender = UUID()
    private static let shortcuts = [
        WindowManagerShortcut(modifiers: [.control], key: "left", action: WindowManagerShortcut.focus(.left)),
        WindowManagerShortcut(modifiers: [.option, .shift], key: "h", action: WindowManagerShortcut.move(.left)),
        WindowManagerShortcut(modifiers: hyper, key: "h", action: WindowManagerShortcut.move(.right)),
        WindowManagerShortcut(modifiers: [.option], key: "1", action: WindowManagerShortcut.goToWorkspace("1")),
        WindowManagerShortcut(modifiers: [.option], key: nil, action: WindowManagerShortcut.goToWorkspace("9")),
    ]

    /// macOS's table as System Settings saves it: number, key code, modifier flags.
    private static func hotkey(_ code: Int, _ flags: Int, enabled: Bool = true) -> [String: Any] {
        ["enabled": enabled, "value": ["parameters": [65535, code, flags], "type": "standard"]]
    }

    @Test func findsWhatMacOSAndKeyPathRulesAlreadyUseAndWhatItCannotCheck() {
        let macOS = ShortcutClashFinder.macOSShortcuts([
            "79": Self.hotkey(123, 0x840000), // Move left a space: Control-Left (with the arrow-key flag)
            "81": Self.hotkey(124, 0x840000),
            "118": Self.hotkey(18, 0x80000, enabled: false), // Option-1, turned off
            "64": Self.hotkey(49, 0x100000),
            "999": Self.hotkey(4, 0x80000 | 0x20000), // one KeyPath has no name for
            "15": Self.hotkey(300, 0x100000), // a key KeyPath has no name for
        ])
        let rules = ShortcutClashFinder.ruleOutputs(
            collections: [
                RuleCollection(id: Self.sender, name: "Sends it", summary: "", category: .custom, mappings: [
                    KeyMapping(input: "f5", action: .keystroke(key: "A-1")), KeyMapping(input: "f7", action: .keystroke(key: "A-1")),
                ]),
                RuleCollection(name: "Off", summary: "", category: .custom,
                               mappings: [KeyMapping(input: "f6", action: .keystroke(key: "A-S-h"))], isEnabled: false),
                RuleCollection(id: RuleCollectionIdentifier.windowManagerMenu, name: "The menu itself", summary: "", category: .custom,
                               mappings: [KeyMapping(input: "h", action: .keystroke(key: "A-S-h"))]),
            ],
            customRules: [
                CustomRule(title: "Caps is Hyper", input: "caps", action: .keystroke(key: "esc"),
                           behavior: .dualRole(DualRoleBehavior(tapAction: .keystroke(key: "esc"), holdAction: .hyper))),
                CustomRule(title: "Plain", input: "a", action: .keystroke(key: "b")),
            ]
        )
        #expect(rules.hasHyperKey)
        #expect(rules.sent.map(\.name) == ["Sends it", "Sends it"])

        let found = ShortcutClashFinder.clashes(for: Self.shortcuts, macOS: macOS, sentByRules: rules.sent, hasHyperKey: rules.hasHyperKey)
        #expect(found.map { clash in
            let who = switch clash.party {
            case let .macOS(name): "macOS, \(name)"
            case let .keyPathRule(name, rule): "rule, \(name), \(rule == .collection(Self.sender) ? "its group" : "?")"
            case .unchecked: "unchecked"
            }
            return "\(clash.shortcut.modifiers.symbols)\(clash.shortcut.key ?? "?"): \(who)"
        } == [
            "⌃left: macOS, Move left a space",
            "⌥⇧h: macOS, a macOS keyboard shortcut",
            "⌥1: rule, Sends it, its group",
            "⌃⌥⇧⌘h: unchecked",
        ])
        #expect(found.map(\.isKnown) == [true, true, true, false])
    }

    @Test func noHyperKeyMeansNothingToTry() {
        let found = ShortcutClashFinder.clashes(for: Self.shortcuts, macOS: [], sentByRules: [], hasHyperKey: false)
        #expect(found.isEmpty)
    }

    @Test(arguments: [
        ("C-A-S-M-h", "⌃⌥⇧⌘h"), ("M-left", "⌘left"), ("A-S-H", "⌥⇧h"), ("RA-1", "⌥1"),
        ("h", nil), ("esc", nil), ("hyper", nil), ("X-h", nil), ("M-", nil), ("open -a Mail", nil),
    ] as [(String, String?)])
    func readsAShortcutARuleSends(output: String, expected: String?) {
        #expect(ShortcutClashFinder.chord(output).map { $0.modifiers.symbols + $0.key } == expected)
    }
}
