import Foundation

/// Every key KeyPath knows, once, with every name it goes by.
///
/// A key used to be named in some thirty lists, and they disagreed: one suggested "quot" for the
/// apostrophe, which the engine does not know. Add a key or a spelling here, and nowhere else.
/// `KeyNameListLintTests` refuses another list.
package struct KeyNames: Sendable {
    /// What the engine's configuration calls it.
    package let kanata: String
    /// macOS's virtual key code.
    package let code: UInt16?
    /// What the drawn keyboard and the engine's events call it. Nil for a key the drawn keyboard does not have.
    package let event: String?
    /// What a list of keys to type offers, when the engine's own name is a symbol.
    package let typed: String
    /// Every other spelling that means this key. Not its symbol: "⇥" is Tab to a person and End to the engine.
    package let others: [String]
    /// As on a keycap. Nil when its name, in capitals, is the label.
    package let symbol: String?

    private init(
        _ kanata: String, _ code: UInt16? = nil, event: String? = nil, typed: String? = nil,
        also others: [String] = [], symbol: String? = nil
    ) {
        self.kanata = kanata
        self.code = code
        self.event = event ?? (code == nil ? nil : kanata)
        self.typed = typed ?? kanata
        self.others = others
        self.symbol = symbol
    }

    /// A key of the number pad, which has no `event` name. The drawn keyboard does not have one.
    private static func pad(_ kanata: String, _ code: UInt16, typed: String? = nil) -> KeyNames {
        KeyNames(undrawn: kanata, code: code, typed: typed ?? kanata)
    }

    private init(undrawn kanata: String, code: UInt16, typed: String) {
        self.kanata = kanata
        self.code = code
        event = nil
        self.typed = typed
        others = []
        symbol = nil
    }

    /// The engine must know every `kanata` name: `GeneratorKeyNameTests` asks it.
    package static let all: [KeyNames] = letters + digits + functionKeys + [
        KeyNames("min", 27, event: "minus", also: ["hyphen", "-", "−"], symbol: "-"),
        KeyNames("eql", 24, event: "equal", also: ["equals", "="], symbol: "="),
        KeyNames("grv", 50, event: "grave", also: ["backtick", "`"], symbol: "`"),
        KeyNames("[", 33, event: "leftbrace", typed: "lbrc", also: ["leftbracket", "lbrack"], symbol: "["),
        KeyNames("]", 30, event: "rightbrace", typed: "rbrc", also: ["rightbracket", "rbrack"], symbol: "]"),
        KeyNames("\\", 42, event: "backslash", typed: "bsls", also: ["bksl"], symbol: "\\"),
        KeyNames(";", 41, event: "semicolon", typed: "scln", symbol: ";"),
        KeyNames("'", 39, event: "apostrophe", typed: "quot", also: ["apos", "quote"], symbol: "'"),
        KeyNames(",", 43, event: "comma", typed: "comm", symbol: ","),
        KeyNames(".", 47, event: "dot", typed: "dot", also: ["period"], symbol: "."),
        KeyNames("/", 44, event: "slash", typed: "slsh", also: ["forwardslash"], symbol: "/"),
        KeyNames("lpar", also: ["("]),
        KeyNames("rpar", also: [")"]),

        KeyNames("spc", 49, event: "space", also: ["spacebar", "sp", "␠", "␣"], symbol: "⎵"),
        KeyNames("ret", 36, event: "enter", also: ["return", "⏎"], symbol: "↩"),
        KeyNames("tab", 48, also: ["⭾"], symbol: "⇥"),
        KeyNames("bspc", 51, event: "backspace", also: ["␈"], symbol: "⌫"),
        KeyNames("del", 117, also: ["delete", "forwarddelete"], symbol: "⌦"),
        KeyNames("esc", 53, also: ["escape"], symbol: "⎋"),

        KeyNames("lmet", 55, event: "leftmeta", also: ["cmd", "command", "lcmd", "leftcmd", "left command", "meta", "met"], symbol: "⌘"),
        KeyNames("rmet", 54, event: "rightmeta", also: ["rcmd", "rightcmd", "right command"], symbol: "⌘"),
        KeyNames("lsft", 56, event: "leftshift", also: ["shift", "lshift", "left shift"], symbol: "⇧"),
        KeyNames("rsft", 60, event: "rightshift", also: ["rshift", "right shift"], symbol: "⇧"),
        KeyNames("lctl", 59, event: "leftctrl", also: ["ctrl", "control", "lctrl", "left control"], symbol: "⌃"),
        KeyNames("rctl", 62, event: "rightctrl", also: ["rctrl", "right control"], symbol: "⌃"),
        KeyNames("lalt", 58, event: "leftalt", also: ["alt", "opt", "option", "lopt", "left option"], symbol: "⌥"),
        KeyNames("ralt", 61, event: "rightalt", also: ["ropt", "right option"], symbol: "⌥"),
        KeyNames("caps", 57, event: "capslock", also: ["capslk", "caps lock"], symbol: "⇪"),
        KeyNames("fn", 63, also: ["function"], symbol: "fn"),

        KeyNames("left", 123, also: ["arrowleft"], symbol: "←"),
        KeyNames("right", 124, also: ["arrowright", "rght"], symbol: "→"),
        KeyNames("down", 125, also: ["arrowdown"], symbol: "↓"),
        KeyNames("up", 126, also: ["arrowup"], symbol: "↑"),
        KeyNames("home", 115, symbol: "Home"),
        KeyNames("end", 119, symbol: "End"),
        KeyNames("pgup", 116, event: "pageup", also: ["page up"], symbol: "PgUp"),
        KeyNames("pgdn", 121, event: "pagedown", also: ["page down"], symbol: "PgDn"),
        // A Mac's Help key is a PC keyboard's Insert, which is the only name the engine has for it.
        KeyNames("ins", 114, event: "help", also: ["insert"], symbol: "Help"),

        // Between Left Shift and Z on ISO keyboards; before Right Shift on Brazilian and Japanese ones.
        KeyNames("nubs", 10, event: "intlbackslash", also: ["102d"]),
        KeyNames("ro", 94, event: "intlro"),
        KeyNames("kana", 104, event: "hangeul", also: ["hangul", "lang1"]),
        KeyNames("eisu", also: ["hanja", "lang2"]),

        pad("kp0", 82), pad("kp1", 83), pad("kp2", 84), pad("kp3", 85), pad("kp4", 86),
        pad("kp5", 87), pad("kp6", 88), pad("kp7", 89), pad("kp8", 91), pad("kp9", 92),
        pad("kp.", 65, typed: "kpdot"), pad("kp*", 67, typed: "kpas"), pad("kp+", 69, typed: "kppl"),
        pad("kp/", 75, typed: "kpsl"), pad("kp-", 78, typed: "kpmn"), pad("kprt", 76),
        // A Mac keypad's Clear sends Num Lock's code. The engine's "clr" is another key.
        pad("nlck", 71),

        KeyNames("brdn", also: ["brightness down", "brightnessdown"]),
        KeyNames("brup", also: ["brightness up", "brightnessup"]),
        KeyNames("volu", also: ["volume up", "volumeup"]),
        KeyNames("vold", also: ["volume down", "volumedown"]),
        KeyNames("mute"),
        KeyNames("pp", also: ["play", "playpause", "play/pause"]),
        KeyNames("next", also: ["next track"]),
        KeyNames("prev", also: ["previous", "prev track"]),
        KeyNames("eject"),

        KeyNames("slck"), KeyNames("pause"), KeyNames("menu"), KeyNames("comp"), KeyNames("ssrq")
    ]

    private static let letters = [
        ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9), ("b", 11),
        ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("i", 34), ("p", 35),
        ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46)
    ].map { KeyNames($0.0, UInt16($0.1), symbol: $0.0.uppercased()) }

    private static let digits = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29].enumerated()
        .map { KeyNames("\(($0.offset + 1) % 10)", UInt16($0.element), symbol: "\(($0.offset + 1) % 10)") }

    /// F1 to F19 have codes on a Mac. The engine knows five more.
    private static let functionKeys = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80]
        .enumerated().map { KeyNames("f\($0.offset + 1)", UInt16($0.element)) } + (20 ... 24).map { KeyNames("f\($0)") }

    /// Shift, Control, Option or Command, on either side.
    package var isModifier: Bool {
        ["lsft", "rsft", "lctl", "rctl", "lalt", "ralt", "lmet", "rmet"].contains(kanata)
    }

    /// The character it types without Shift on a US keyboard. Nil for Space and keys that type none.
    package var character: String? {
        guard let symbol, symbol.count == 1, symbol.first?.isASCII == true else { return nil }
        return symbol.lowercased()
    }

    /// As macOS menus show it, where that is not what the keycap says.
    package var menuSymbol: String? {
        switch kanata {
        case "home": "↖"
        case "end": "↘"
        case "pgup": "⇞"
        case "pgdn": "⇟"
        default: symbol
        }
    }

    /// Every spelling of this key, in lower case.
    package var spellings: [String] {
        [kanata, event, typed].compactMap(\.self) + others
    }

    /// Traps if two keys claim one spelling, so the table cannot contradict itself.
    private static let byName = Dictionary(uniqueKeysWithValues: all.flatMap { key in Set(key.spellings).map { ($0, key) } })
    private static let byCode = Dictionary(all.compactMap { key in key.code.map { ($0, key) } }, uniquingKeysWith: { first, _ in first })

    /// The key a name means, however it is spelled. Nil for a name that is not one key.
    package static func key(_ name: String) -> KeyNames? {
        byName[name] ?? byName[name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    /// The key macOS means by a virtual key code.
    package static func key(code: UInt16) -> KeyNames? {
        byCode[code]
    }
}
