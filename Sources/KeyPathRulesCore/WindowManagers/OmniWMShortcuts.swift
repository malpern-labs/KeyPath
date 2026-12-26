import Foundation

/// OmniWM's shortcuts, from the `hotkeys` list in its `settings.luau`: one `id` and `binding`
/// per action. A list the person supplies is complete, so OmniWM's own shortcuts apply only
/// when the file has none.
package enum OmniWMShortcuts {
    package static let builtInVersion = "0.9.7"

    private typealias Modifiers = WindowManagerShortcut.Modifiers
    private typealias Action = WindowManagerShortcut.Action
    private struct Chord: Equatable {
        var modifiers: Modifiers
        /// Nil for a mouse button, a key the menu can't use, or a modifier the menu can't press.
        var key: String?
    }

    package static func read(settings text: String) throws -> (shortcuts: [WindowManagerShortcut], areBuiltIn: Bool) {
        let settings: LuauTable
        do { settings = try LuauTable(settings: text) } catch let error as LuauTable.Unreadable { throw unreadable(line: error.line) }

        var hyper: Modifiers = [.control, .option, .shift, .command]
        if let value = settings.fields["general"] {
            guard let general = value.table else { throw unreadable(line: value.line) }
            if let enabled = general.fields["hotkeysEnabled"] {
                guard let isOn = enabled.bool else { throw unreadable(line: enabled.line) }
                guard isOn else { throw WindowManagerReadError(String(localized: "OmniWM’s shortcuts are turned off in its settings.")) }
            }
            if let value = general.fields["hyperKeyModifiers"] {
                guard let names = value.string, let parsed = chord("\(names)+a", hyper: []) else { throw unreadable(line: value.line) }
                hyper = parsed.modifiers
            }
        }

        var bindings: [(id: String, chord: Chord)] = []
        guard let hotkeys = settings.fields["hotkeys"] else {
            return (builtIn.compactMap { id, binding in chord(binding, hyper: hyper).map { shortcut(id, $0) } }, true)
        }
        guard let rows = hotkeys.table, rows.fields.isEmpty else { throw unreadable(line: hotkeys.line) }
        var seen: Set<String> = []
        for row in rows.list {
            guard let fields = row.table?.fields, let id = fields["id"]?.string else { throw unreadable(line: row.line) }
            let binding = fields["binding"]
            guard binding == nil || binding?.string != nil else { throw unreadable(line: binding?.line ?? row.line) }
            // OmniWM refuses a file that lists an action twice.
            guard seen.insert(id).inserted else { throw unreadable(line: row.line) }
            // These work only inside OmniWM's own palette and overview.
            if id.hasPrefix("palette.") || id.hasPrefix("overview.") { continue }
            guard let source = binding?.string, source.lowercased() != "unassigned" else { continue }
            guard let chord = chord(source, hyper: hyper) else {
                throw WindowManagerReadError(String(localized: "KeyPath can’t read the OmniWM shortcut “\(source)”."))
            }
            bindings.append((id, chord))
        }
        // The two actions OmniWM keeps when the list leaves them out and their keys are free.
        for (id, binding) in builtIn where ["undo", "redo"].contains(id) && !seen.contains(id) {
            if let chord = chord(binding, hyper: hyper), !bindings.contains(where: { $0.chord == chord }) { bindings.append((id, chord)) }
        }
        return (bindings.map { shortcut($0.id, $0.chord) }, false)
    }

    private static func unreadable(line: Int) -> WindowManagerReadError {
        WindowManagerReadError(String(
            localized: "KeyPath can’t read line \(line) of OmniWM’s settings file. It can read shortcuts that are written out in full, but not ones worked out by code."
        ))
    }

    private static func shortcut(_ id: String, _ chord: Chord) -> WindowManagerShortcut {
        WindowManagerShortcut(modifiers: chord.modifiers, key: chord.key, action: action(for: id))
    }

    // MARK: Built in

    private static let builtIn: [(id: String, binding: String)] =
        (1 ... 9).flatMap { number in [
            ("switchWorkspace.\(number - 1)", "Option+\(number)"), ("moveToWorkspace.\(number - 1)", "Option+Shift+\(number)"),
            ("focusColumn.\(number - 1)", "Control+Option+\(number)"),
        ] } + ["left", "right", "up", "down"].flatMap { direction in [
            ("focus.\(direction)", "Option+\(direction) Arrow"), ("move.\(direction)", "Option+Shift+\(direction) Arrow"),
        ] } + [
            ("focusPrevious", "Option+Tab"), ("focusColumnFirst", "Option+Home"), ("focusColumnLast", "Option+End"),
            ("focusMonitorNext", "Control+Command+Tab"), ("focusMonitorLast", "Control+Command+Grave"),
            ("workspaceBackAndForth", "Control+Option+Tab"),
            ("moveWindowToWorkspaceUp", "Control+Option+Shift+Up Arrow"), ("moveWindowToWorkspaceDown", "Control+Option+Shift+Down Arrow"),
            ("moveColumnToWorkspaceUp", "Control+Option+Shift+Page Up"), ("moveColumnToWorkspaceDown", "Control+Option+Shift+Page Down"),
            ("moveColumn.left", "Control+Option+Shift+Left Arrow"), ("moveColumn.right", "Control+Option+Shift+Right Arrow"),
            ("moveColumnToFirst", "Control+Option+Home"), ("moveColumnToLast", "Control+Option+End"),
            ("resizeContainerPrimarySpan.shrink", "Option+Minus"), ("resizeContainerPrimarySpan.grow", "Option+Equal"),
            ("resizeWindowSecondarySpan.shrink", "Option+Shift+Minus"), ("resizeWindowSecondarySpan.grow", "Option+Shift+Equal"),
            ("resetWindowSecondarySpan", "Control+Option+R"), ("cycleSizeForward", "Option+Period"), ("cycleSizeBackward", "Option+Comma"),
            ("toggleContainerFullPrimarySpan", "Option+Shift+F"), ("expandContainerToAvailablePrimarySpan", "Control+Option+F"),
            ("balanceSizes", "Option+Shift+B"), ("toggleFullscreen", "Option+Return"), ("raiseAllFloatingWindows", "Option+Shift+R"),
            ("toggleColumnTabbed", "Option+T"), ("toggleWorkspaceLayout", "Option+Shift+L"),
            ("toggleQuakeTerminal", "Option+Grave"), ("toggleOverview", "Option+Shift+O"),
            ("openCommandPalette", "Control+Option+Space"), ("openMenuAnywhere", "Control+Option+M"),
            ("undo", "Option+Command+Z"), ("redo", "Option+Shift+Command+Z"),
        ]

    // MARK: Chords

    private static let keys: [String: String] = {
        var keys = [
            "return": "enter", "tab": "tab", "space": "space", "delete": "backspace", "forwarddelete": "del",
            "leftarrow": "left", "downarrow": "down", "uparrow": "up", "rightarrow": "right",
            "home": "home", "end": "end", "pageup": "pageup", "pagedown": "pagedown",
            "minus": "minus", "-": "minus", "equal": "equal", "=": "equal", "leftbracket": "leftbrace", "[": "leftbrace",
            "rightbracket": "rightbrace", "]": "rightbrace", "backslash": "backslash", "\\": "backslash",
            "semicolon": "semicolon", ";": "semicolon", "quote": "apostrophe", "'": "apostrophe", "grave": "grave", "`": "grave",
            "comma": "comma", ",": "comma", "period": "dot", ".": "dot", "slash": "slash", "/": "slash",
        ]
        for key in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) + (1 ... 19).map({ "f\($0)" }) {
            keys[key] = key
        }
        return keys
    }()

    /// "Option+Shift+Left Arrow". Nil when a modifier isn't one OmniWM has.
    private static func chord(_ source: String, hyper: Modifiers) -> Chord? {
        var parts = source.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.filter { !$0.isWhitespace } }
        guard let key = parts.popLast() else { return nil }
        var chord = Chord(modifiers: [], key: keys[key])
        for part in parts {
            // The menu presses the left one of each modifier.
            if part.hasPrefix("right") { chord.key = nil }
            switch part.replacing(/^(left|right)/, with: "") {
            case "control": chord.modifiers.insert(.control)
            case "option": chord.modifiers.insert(.option)
            case "shift": chord.modifiers.insert(.shift)
            case "command": chord.modifiers.insert(.command)
            case "hyper" where !hyper.isEmpty: chord.modifiers.formUnion(hyper)
            default: return nil
            }
        }
        return chord
    }

    // MARK: Actions

    /// Actions every window manager shares, and plain names for the rest of OmniWM's own shortcuts.
    /// Its "primary span" is a width and its "secondary span" a height, unless the strip is vertical.
    private static let actions: [String: Action] = [
        "workspaceBackAndForth": WindowManagerShortcut.lastWorkspace,
        "switchWorkspace.next": WindowManagerShortcut.goToWorkspace("next"),
        "switchWorkspace.previous": WindowManagerShortcut.goToWorkspace("prev"),
        "focusWindowDownOrTop": WindowManagerShortcut.focusNext,
        "focusWindowUpOrBottom": WindowManagerShortcut.focusPrevious,
        "focusPrevious": Action(.focus, String(localized: "Focus last window"), shortName: String(localized: "Back")),
        "focusColumnFirst": Action(.focus, String(localized: "Focus first column"), shortName: String(localized: "First")),
        "focusColumnLast": Action(.focus, String(localized: "Focus last column"), shortName: String(localized: "Last")),
        "resizeContainerPrimarySpan.shrink": WindowManagerShortcut.shrink,
        "resizeContainerPrimarySpan.grow": WindowManagerShortcut.grow,
        "toggleFullscreen": WindowManagerShortcut.fullScreen,
        "toggleFocusedWindowFloating": WindowManagerShortcut.float,
        "toggleColumnTabbed": Action(.layout, String(localized: "Tabbed column"), shortName: String(localized: "Tabs")),
        "moveWindowToWorkspaceUp": Action(.sendToWorkspace, String(localized: "Send to workspace above"), shortName: String(localized: "Up")),
        "moveWindowToWorkspaceDown": Action(.sendToWorkspace, String(localized: "Send to workspace below"), shortName: String(localized: "Down")),
        "moveColumnToWorkspaceUp": Action(.sendToWorkspace, String(localized: "Send column to workspace above"), shortName: String(localized: "Up")),
        "moveColumnToWorkspaceDown": Action(.sendToWorkspace, String(localized: "Send column to workspace below"), shortName: String(localized: "Down")),
        "moveColumnToFirst": Action(.move, String(localized: "Move column to start"), shortName: String(localized: "Start")),
        "moveColumnToLast": Action(.move, String(localized: "Move column to end"), shortName: String(localized: "End")),
        "resizeWindowSecondarySpan.shrink": Action(.resize, String(localized: "Make window shorter"), shortName: String(localized: "Shorter")),
        "resizeWindowSecondarySpan.grow": Action(.resize, String(localized: "Make window taller"), shortName: String(localized: "Taller")),
        "resetWindowSecondarySpan": Action(.resize, String(localized: "Reset window height"), shortName: String(localized: "Reset")),
        "cycleSizeForward": Action(.resize, String(localized: "Next size"), shortName: String(localized: "Next")),
        "cycleSizeBackward": Action(.resize, String(localized: "Previous size"), shortName: String(localized: "Prev")),
        "toggleContainerFullPrimarySpan": Action(.resize, String(localized: "Full-width column"), shortName: String(localized: "Full")),
        "expandContainerToAvailablePrimarySpan": Action(.resize, String(localized: "Widen column to fill space"), shortName: String(localized: "Fill")),
        "raiseAllFloatingWindows": Action(.float, String(localized: "Bring floating windows to front"), shortName: String(localized: "Front")),
        "toggleQuakeTerminal": Action(.other, String(localized: "Quake terminal"), shortName: String(localized: "Quake")),
        "toggleOverview": Action(.other, String(localized: "Overview"), shortName: String(localized: "Overview")),
        "openCommandPalette": Action(.other, String(localized: "Command palette"), shortName: String(localized: "Palette")),
        "openMenuAnywhere": Action(.other, String(localized: "Menu anywhere"), shortName: String(localized: "Menu")),
        "toggleWorkspaceLayout": Action(.layout, String(localized: "Switch layout"), shortName: String(localized: "Layout")),
    ]

    /// OmniWM counts these from 0 and the rest from 1.
    private static let countedFromZero: Set = ["switchWorkspace", "moveToWorkspace", "moveColumnToWorkspace", "focusColumn"]

    /// The first match says where an action is listed.
    private static let kinds: [(prefix: String, kind: WindowManagerShortcut.Kind)] = [
        ("focus", .focus), ("switchWorkspace", .goToWorkspace), ("moveToWorkspace", .sendToWorkspace),
        ("moveWindowToWorkspace", .sendToWorkspace), ("moveColumnToWorkspace", .sendToWorkspace), ("moveWorkspace", .other),
        ("moveToRoot", .layout), ("move", .move), ("resize", .resize), ("reset", .resize), ("cycle", .resize), ("balance", .resize),
        ("expand", .resize), ("toggleContainerFull", .resize), ("raiseAllFloating", .float), ("rescueOffscreen", .float),
        ("toggleNativeFullscreen", .fullScreen), ("align", .layout), ("center", .layout), ("setCenter", .layout),
        ("setVisible", .layout), ("preselect", .layout), ("toggleSplit", .layout), ("swapSplit", .layout),
    ]

    private static func action(for id: String) -> Action {
        if let action = actions[id] { return action }
        let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
        guard let name = parts.first else { return Action(.other, id) }
        let argument = parts.dropFirst().first
        let number = argument.flatMap(Int.init).map { String($0 &+ (countedFromZero.contains(name) ? 1 : 0)) }
        switch name {
        case "focus": if let direction = argument.flatMap(WindowManagerShortcut.Direction.init) { return WindowManagerShortcut.focus(direction) }
        case "move": if let direction = argument.flatMap(WindowManagerShortcut.Direction.init) { return WindowManagerShortcut.move(direction) }
        case "switchWorkspace": if let number { return WindowManagerShortcut.goToWorkspace(number) }
        case "moveToWorkspace": if let number { return WindowManagerShortcut.sendToWorkspace(number) }
        default: break
        }
        // OmniWM's own name for it: "toggleQuakeTerminal" is "Toggle quake terminal".
        var words = name.replacing(/[A-Z]/) { " \($0.output.lowercased())" }.split(separator: " ").map(String.init)
        if name.hasPrefix("resize"), let argument, ["shrink", "grow"].contains(argument) {
            words[0] = argument
        } else if let last = number ?? argument {
            words.append(last)
        }
        let title = words.joined(separator: " ")
        let keycap = ["toggle", "open"].contains(words[0]) && words.count > 1 ? words[1].capitalized : nil
        return Action(
            kinds.first { name.hasPrefix($0.prefix) }?.kind ?? .other,
            title.prefix(1).uppercased() + title.dropFirst(), shortName: number ?? keycap
        )
    }
}
