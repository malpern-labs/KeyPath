import Foundation

/// One shortcut a window manager has, in terms every window manager shares.
package struct WindowManagerShortcut: Equatable, Sendable {
    package struct Modifiers: OptionSet, Hashable, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) {
            self.rawValue = rawValue
        }

        package static let control = Self(rawValue: 1)
        package static let option = Self(rawValue: 2)
        package static let shift = Self(rawValue: 4)
        package static let command = Self(rawValue: 8)

        fileprivate static let all: [(modifier: Self, key: String, symbol: String)] = [
            (.control, "lctl", "⌃"), (.option, "lalt", "⌥"), (.shift, "lsft", "⇧"), (.command, "lmet", "⌘"),
        ]

        package var symbols: String {
            Self.all.filter { contains($0.modifier) }.map(\.symbol).joined()
        }

        fileprivate var keys: [String] {
            Self.all.filter { contains($0.modifier) }.map(\.key)
        }
    }

    /// Menu order. Everything a reader has no name for is `.other`, under the app's own words.
    package enum Kind: Int, Sendable {
        case focus, move, goToWorkspace, sendToWorkspace, resize, layout, float, fullScreen, other
    }

    package enum Direction: String, CaseIterable, Sendable {
        case left, down, up, right
    }

    package var modifiers: Modifiers
    /// KeyPath's name for the physical key, or nil for one the menu can't use.
    package var key: String?
    package var kind: Kind
    package var direction: Direction?
    package var title: String
    /// The workspace or column, or "Next", for a keycap with no room for the title.
    package var shortName: String?

    package init(modifiers: Modifiers, key: String?, action: Action) {
        self.modifiers = modifiers
        self.key = key
        kind = action.kind
        direction = action.direction
        title = action.title
        shortName = action.shortName
    }

    // MARK: Shared names

    package struct Action: Equatable, Sendable {
        let kind: Kind
        var direction: Direction?
        let title: String
        var shortName: String?

        init(_ kind: Kind, _ title: String, direction: Direction? = nil, shortName: String? = nil) {
            (self.kind, self.title, self.direction, self.shortName) = (kind, title, direction, shortName)
        }
    }

    package static let focusNext = Action(.focus, String(localized: "Focus next"), shortName: String(localized: "Next"))
    package static let focusPrevious = Action(.focus, String(localized: "Focus previous"), shortName: String(localized: "Prev"))

    package static func focus(_ direction: Direction) -> Action {
        let title = switch direction {
        case .left: String(localized: "Focus left")
        case .down: String(localized: "Focus down")
        case .up: String(localized: "Focus up")
        case .right: String(localized: "Focus right")
        }
        return Action(.focus, title, direction: direction)
    }

    package static func move(_ direction: Direction) -> Action {
        let title = switch direction {
        case .left: String(localized: "Move left")
        case .down: String(localized: "Move down")
        case .up: String(localized: "Move up")
        case .right: String(localized: "Move right")
        }
        return Action(.move, title, direction: direction)
    }

    package static func goToWorkspace(_ name: String) -> Action {
        let title = switch name.lowercased() {
        case "next": String(localized: "Next workspace")
        case "prev": String(localized: "Previous workspace")
        default: String(localized: "Workspace \(name)")
        }
        return Action(.goToWorkspace, title, shortName: shortName(ofWorkspace: name))
    }

    private static func shortName(ofWorkspace name: String) -> String {
        switch name.lowercased() {
        case "next": String(localized: "Next")
        case "prev": String(localized: "Prev")
        default: name
        }
    }

    package static let lastWorkspace = Action(.goToWorkspace, String(localized: "Last workspace"))

    package static func sendToWorkspace(_ name: String, following: Bool = false) -> Action {
        let title = switch (name.lowercased(), following) {
        case ("next", false): String(localized: "Send to next workspace")
        case ("next", true): String(localized: "Send to next workspace and follow")
        case ("prev", false): String(localized: "Send to previous workspace")
        case ("prev", true): String(localized: "Send to previous workspace and follow")
        case (_, false): String(localized: "Send to workspace \(name)")
        case (_, true): String(localized: "Send to workspace \(name) and follow")
        }
        return Action(.sendToWorkspace, title, shortName: shortName(ofWorkspace: name))
    }

    package static let shrink = Action(.resize, String(localized: "Shrink"))
    package static let grow = Action(.resize, String(localized: "Grow"))
    package static let float = Action(.float, String(localized: "Float"))
    package static let fullScreen = Action(.fullScreen, String(localized: "Full screen"))
}

/// The Leader Key menu for the window manager that is running: its own shortcuts,
/// each on the same key without the app's main modifier.
package struct WindowManagerMenu: Equatable, Sendable {
    package struct Row: Equatable, Sendable {
        package let shortcut: WindowManagerShortcut
        package let key: String
        /// What is still held in the menu: nothing, Shift, Control, or both.
        package let held: WindowManagerShortcut.Modifiers

        /// The workspace or column this row is for, when its key is that number.
        fileprivate var number: Int? {
            guard let number = shortcut.shortName.flatMap(Int.init), 1 ... 10 ~= number, key == String(number % 10) else { return nil }
            return number
        }

        fileprivate var titleWithoutNumber: String {
            shortcut.title.replacingOccurrences(of: shortcut.shortName ?? "", with: "")
        }

        /// This row's title for a run of numbers: "Workspace 1–10".
        package func title(through last: Self) -> String {
            guard let first = shortcut.shortName, let end = last.shortcut.shortName, first != end else { return shortcut.title }
            return shortcut.title.replacingOccurrences(of: first, with: "\(first)–\(end)")
        }
    }

    package static let layer = "tiling-menu"

    package let appName: String
    package let bundleID: String
    package let mainModifier: WindowManagerShortcut.Modifiers
    package let rows: [Row]
    /// Shortcuts the menu can't offer: another modifier, or a key it can't use.
    package let hiddenCount: Int
    /// Something the person should know about the list, in the app's settings.
    package let note: String?

    package init(appName: String, bundleID: String, shortcuts: [WindowManagerShortcut], note: String? = nil) {
        self.appName = appName
        self.bundleID = bundleID
        self.note = note
        let main = Self.mainModifier(of: shortcuts)
        mainModifier = main
        let rows = shortcuts.compactMap { shortcut -> Row? in
            let held = shortcut.modifiers.subtracting(main)
            guard !main.isEmpty, shortcut.modifiers.isSuperset(of: main), held.isSubset(of: [.shift, .control]),
                  let key = shortcut.key, Self.order(of: key) != nil
            else { return nil }
            return Row(shortcut: shortcut, key: key, held: held)
        }
        self.rows = rows.sorted { Self.rank($0).lexicographicallyPrecedes(Self.rank($1)) }
        hiddenCount = shortcuts.count - rows.count
    }

    /// The modifiers most shortcuts share. Shift marks a second action on the same
    /// key, so it counts only when every one of those shortcuts has it.
    package static func mainModifier(of shortcuts: [WindowManagerShortcut]) -> WindowManagerShortcut.Modifiers {
        let groups = Dictionary(grouping: shortcuts.map(\.modifiers)) { $0.subtracting(.shift) }.filter { !$0.key.isEmpty }
        guard let (base, all) = groups.max(by: { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) })
        else { return [] }
        return all.allSatisfy { $0.contains(.shift) } ? base.union(.shift) : base
    }

    // MARK: Order

    /// Keys the menu can use, in the order rows are listed. Escape closes the menu,
    /// so a shortcut on it can't be offered.
    private static let keys = "1 2 3 4 5 6 7 8 9 0 a b c d e f g h i j k l m n o p q r s t u v w x y z".split(separator: " ").map(String.init)
        + ["minus", "equal", "leftbrace", "rightbrace", "backslash", "semicolon", "apostrophe", "grave", "comma", "dot", "slash",
           "space", "enter", "tab", "backspace", "del", "left", "down", "up", "right", "home", "end", "pageup", "pagedown"]
        + (1 ... 19).map { "f\($0)" }

    private static func order(of key: String) -> Int? {
        keys.firstIndex(of: key)
    }

    private static func rank(_ row: Row) -> [Int] {
        let direction = row.shortcut.direction.flatMap(WindowManagerShortcut.Direction.allCases.firstIndex) ?? .max
        return [row.shortcut.kind.rawValue, direction, row.held.rawValue, order(of: row.key) ?? .max]
    }

    // MARK: List

    /// The rows as the list shows them: three or more numbered workspaces or columns in a
    /// row, each on its own number (0 for 10), are one line. "Workspace 1–10" says as much as ten lines.
    package var listLines: [[Row]] {
        rows.reduce(into: []) { lines, row in
            if let last = lines.last?.last, let number = row.number, last.number == number - 1,
               last.shortcut.modifiers == row.shortcut.modifiers, last.titleWithoutNumber == row.titleWithoutNumber
            {
                lines[lines.count - 1].append(row)
            } else {
                lines.append([row])
            }
        }.flatMap { $0.count < 3 ? $0.map { [$0] } : [$0] }
    }

    // MARK: Rules

    /// Stands in for whichever app may run next. Whether a rule can be saved must
    /// not depend on the app that is running now.
    package static let anyApp = Self(
        appName: "", bundleID: "", shortcuts: [.init(modifiers: .option, key: "h", action: WindowManagerShortcut.focus(.left))]
    )

    /// Fill the person's rule with the running app's keys for one config. The rule
    /// is stored empty, so nothing generated here is ever saved as theirs. With no
    /// app running the rule adds nothing, not even its Leader key.
    package static func filling(_ collections: [RuleCollection], with menu: WindowManagerMenu?) -> [RuleCollection] {
        collections.compactMap { collection in
            guard collection.id == RuleCollectionIdentifier.windowManagerMenu, collection.isEnabled else { return collection }
            guard let menu, !menu.rows.isEmpty else { return nil }
            var filled = collection
            filled.mappings = menu.mappings
            return filled
        }
    }

    package var mappings: [KeyMapping] {
        let byKey = Dictionary(grouping: rows, by: \.key)
        let usesControl = rows.contains { $0.held.contains(.control) }
        var mappings = Self.keys.compactMap { key in
            byKey[key].map { KeyMapping(input: key, action: .rawKanata(Self.action(for: $0, usesControl: usesControl)), description: $0.first?.shortcut.title) }
        }
        // The menu closes on the first key that isn't a modifier. Without these, pressing
        // Shift would close it, and Shift-H would never arrive.
        for (modifier, keys) in [(WindowManagerShortcut.Modifiers.shift, ["lsft", "rsft"]), (.control, ["lctl", "rctl"])]
            where rows.contains(where: { $0.held.contains(modifier) })
        {
            mappings += keys.map { KeyMapping(input: $0, action: .rawKanata("(multi \($0) (layer-while-held \(Self.layer)))")) }
        }
        return mappings
    }

    /// One physical key can hold up to four shortcuts: plain, Shift, Control and both.
    /// A combination the menu doesn't list types nothing.
    private static func action(for rows: [Row], usesControl: Bool) -> String {
        func press(_ held: WindowManagerShortcut.Modifiers) -> String {
            guard let row = rows.first(where: { $0.held == held }) else { return "XX" }
            return "(multi \((row.shortcut.modifiers.keys + [KanataKeyConverter.convertToKanataKey(row.key)]).joined(separator: " ")))"
        }
        func shifted(_ held: WindowManagerShortcut.Modifiers) -> String {
            let plain = press(held), shift = press(held.union(.shift))
            return plain == shift ? plain : "(fork \(plain) \(shift) (lsft rsft))"
        }
        let plain = shifted([]), control = shifted(.control)
        return usesControl ? "(fork \(plain) \(control) (lctl rctl))" : plain
    }
}
