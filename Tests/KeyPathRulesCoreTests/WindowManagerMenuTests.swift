@testable import KeyPathRulesCore
import Testing

struct WindowManagerMenuTests {
    /// "⇧H Move left ⌥⇧H" per row, in menu order.
    private func rows(_ shortcuts: [WindowManagerShortcut]) -> (menu: WindowManagerMenu, rows: [String]) {
        let menu = WindowManagerMenu(appName: "Test", bundleID: "test", shortcuts: shortcuts)
        return (menu, menu.rows.map { "\($0.held.symbols)\($0.key): \($0.shortcut.title) \($0.shortcut.modifiers.symbols)" })
    }

    // MARK: AeroSpace

    private static let aeroSpace = """
    { "main" : { "binding" : {
        "alt-h" : "focus left", "alt-l" : "focus --boundaries-action wrap-around-the-workspace right",
        "alt-shift-h" : "move left", "ctrl-alt-j" : "join-with down",
        "alt-1" : "workspace 1", "alt-b" : "workspace B", "alt-tab" : "workspace-back-and-forth",
        "alt-shift-1" : "move-node-to-workspace 1", "alt-shift-b" : "move-node-to-workspace B; workspace B",
        "alt-shift-minus" : "resize smart -50", "alt-shift-equal" : "resize smart +50",
        "alt-slash" : "layout tiles horizontal vertical", "alt-comma" : "layout accordion horizontal vertical",
        "alt-shift-space" : "layout floating tiling", "alt-f" : "fullscreen",
        "alt-shift-tab" : "move-workspace-to-monitor --wrap-around next", "alt-shift-semicolon" : "mode service",
        "cmd-alt-m" : "exec-and-forget open -a Mail", "ctrl-shift-x" : "close", "alt-esc" : "close",
        "alt-keypad1" : "workspace 9", "cmd-h" : ""
      } },
      "service" : { "binding" : { "esc" : "reload-config; mode main" } } }
    """

    @Test func aeroSpaceShortcutsBecomeOneOrderedMenu() throws {
        let settings = TOMLDocument("""
        # Comments, dotted keys and tables KeyPath has no use for
        start-at-login = true  # yes
        on-focus-changed = ['move-mouse window-lazy-center',
            "layout tiling", # last
        ]
        gaps.outer = { left = 8, right = [{ monitor.main = 16 }, 24] }
        [key-mapping]
            preset = 'qwerty'
        [[on-window-detected]]
            if.app-id = "com.apple.finder"
            run = 'layout floating'
        """)
        #expect(settings.unreadableLines == [])
        let shortcuts = try AeroSpaceShortcuts.read(modes: Self.aeroSpace, settings: settings)
        let (menu, rows) = rows(shortcuts)
        #expect(rows == [
            "h: Focus left ⌥", "l: Focus right ⌥", "⇧h: Move left ⌥⇧",
            "1: Workspace 1 ⌥", "b: Workspace B ⌥", "tab: Last workspace ⌥",
            "⇧1: Send to workspace 1 ⌥⇧", "⇧b: Send to workspace B and follow ⌥⇧",
            "⇧minus: Shrink ⌥⇧", "⇧equal: Grow ⌥⇧", "comma: Accordion ⌥", "slash: Tiles ⌥",
            "⇧space: Float ⌥⇧", "f: Full screen ⌥",
            "⌃j: join-with down ⌃⌥", "⇧semicolon: mode service ⌥⇧", "⇧tab: move-workspace-to-monitor --wrap-around next ⌥⇧",
        ])
        // ⌘⌥M, ⌃⇧X, Escape, the keypad and the blocked ⌘H.
        #expect(menu.hiddenCount == 5)
        // Still ⌥ when most of the shortcuts add Shift.
        let mostlyShifted = shortcuts.filter { [.move, .sendToWorkspace, .resize, .fullScreen].contains($0.kind) }
        #expect(WindowManagerMenu.mainModifier(of: mostlyShifted) == .option)
    }

    // MARK: Spaceman

    @Test(arguments: [
        (name: "no file: the built-in ones", toml: nil, symbols: "⌥", count: 37,
         has: ["h: Focus left ⌥", "⇧h: Move left ⌥⇧", "0: Workspace 10 ⌥", "⇧f: Full screen ⌥⇧", "⇧tab: Move workspace to next display ⌥⇧"], hasNot: []),
        (name: "another modifier", toml: "version = 1\n[shortcuts]\nmodifier = \"ctrl+alt+cmd\"\n[settings.gaps]\ninner = 16", symbols: "⌃⌥⌘", count: 37,
         has: ["h: Focus left ⌃⌥⌘", "⇧space: Float ⌃⌥⇧⌘"], hasNot: ["h: Focus left ⌥"]),
        (name: "moved, removed and added", toml: """
         [shortcuts.bindings]
         "alt+h" = "none"
         "Option + Shift + L" = "move next --follow"
         "alt+p" = "pin"
         "alt++" = "balance"
         """, symbols: "⌥", count: 37,
         has: ["⇧l: Send to next workspace and follow ⌥⇧", "p: pin ⌥", "l: Focus right ⌥"], hasNot: ["h: Focus left ⌥", "⇧l: Move right ⌥⇧"]),
        (name: "only the person's own", toml: "[shortcuts]\ndefaults = false\n[shortcuts.bindings]\n\"cmd+shift+j\" = \"focus down\"", symbols: "⇧⌘", count: 1,
         has: ["j: Focus down ⇧⌘"], hasNot: []),
        (name: "lettered workspaces take their key", toml: """
         [[workspaces]]
         workspace = "H"
         monitor = "main"
         [[rules]]
         bundle_id = "com.example"
         action = "route"
         workspace = "S"
         """, symbols: "⌥", count: 39,
         has: ["h: Workspace H ⌥", "⇧h: Send to workspace H ⌥⇧", "s: Workspace S ⌥"], hasNot: ["h: Focus left ⌥"]),
    ] as [(name: String, toml: String?, symbols: String, count: Int, has: [String], hasNot: [String])])
    func spacemanChangesApplyOverItsOwnShortcuts(_ example: (name: String, toml: String?, symbols: String, count: Int, has: [String], hasNot: [String])) throws {
        let (menu, rows) = try rows(SpacemanShortcuts.read(settings: example.toml.map(TOMLDocument.init)))
        #expect(menu.mainModifier.symbols == example.symbols, "\(example.name)")
        #expect(rows.count == example.count, "\(example.name)")
        #expect(Set(example.has).subtracting(rows).isEmpty, "\(example.name)")
        #expect(Set(example.hasNot).isDisjoint(with: rows), "\(example.name)")
    }

    // MARK: OmniWM

    @Test func omniWMsOwnShortcutsBecomeOneOrderedMenu() throws {
        let own = try OmniWMShortcuts.read(settings: "return { gaps = { size = 4 * 2 } }")
        #expect(own.areBuiltIn)
        let (menu, _) = rows(own.shortcuts)
        #expect(menu.mainModifier == .option)
        #expect(menu.listLines.map { line in
            "\(line[0].held.symbols)\(line[0].key)\(line.count > 1 ? "–\(line[line.count - 1].key)" : ""): \(line[0].title(through: line[line.count - 1]))"
        } == [
            "left: Focus left", "down: Focus down", "up: Focus up", "right: Focus right",
            "tab: Focus last window", "home: Focus first column", "end: Focus last column", "⌃1–9: Focus column 1–9",
            "⇧left: Move left", "⇧down: Move down", "⇧up: Move up", "⇧right: Move right",
            "⌃home: Move column to first", "⌃end: Move column to last",
            "⌃⇧left: Move column left", "⌃⇧right: Move column right",
            "1–9: Workspace 1–9", "⌃tab: Last workspace", "⇧1–9: Send to workspace 1–9",
            "⌃⇧down: Move window to workspace down", "⌃⇧up: Move window to workspace up",
            "⌃⇧pageup: Move column to workspace up", "⌃⇧pagedown: Move column to workspace down",
            "minus: Shrink", "equal: Grow", "comma: Cycle size backward", "dot: Cycle size forward",
            "⌃f: Expand container to available primary span", "⌃r: Reset window secondary span",
            "⇧b: Balance sizes", "⇧f: Toggle container full primary span",
            "⇧minus: Shrink window secondary span", "⇧equal: Grow window secondary span",
            "t: Tabbed column", "⇧l: Switch layout", "⇧r: Raise all floating windows", "enter: Full screen",
            "grave: Toggle quake terminal", "⌃m: Open menu anywhere", "⌃space: Open command palette", "⇧o: Toggle overview",
        ])
        #expect(menu.rows.count == 65)
        // Next and last display on ⌃⌘, undo and redo on ⌥⌘.
        #expect(menu.hiddenCount == 4)
    }

    /// In the form OmniWM's Settings window writes, with a person's comments and code around it.
    @Test func omniWMListIsTheWholeList() throws {
        let read = try OmniWMShortcuts.read(settings: #"""
        --!strict
        --[[ mine,
             hotkeys = {} ]]
        local settings: OmniWMSettings = {
            appRules = { { title = 'it\'s } fine', ["size"] = if big then f(1, 2) else {3} }, [[a "long" } one]] };
            general = { hotkeysEnabled = true, hyperKeyModifiers = "Control+Option+Command", },
            hotkeys = {
                { binding = "Command+H", id = "focus.left" }, -- moved
                { binding = "Left Command+Shift+Left Arrow", id = "move.left" },
                { binding = "Command+0", id = "switchWorkspace.9" },
                { binding = "command + shift + \\", id = "switchWorkspaceSlot.2", modeKey = "H" },
                { binding = "Command+Page Up", id = "toggleShellWidget.my.clock" },
                { binding = "Hyper+Shift+N", id = "focusColumn.1" },
                { binding = "Right Command+J", id = "focus.down" },
                { binding = "Command+MouseButton3", id = "toggleOverview" },
                { binding = "F13", id = "balanceSizes" },
                { binding = "Option+Command+Z", id = "openSettings" },
                { binding = "Unassigned", id = "focus.right" }, { id = "focus.up" },
                { binding = "Default", id = "palette.nextResult" }, { binding = "Command+W", id = "overview.closeSelection" },
            },
        }
        return settings
        """#)
        #expect(!read.areBuiltIn)
        let (menu, rows) = rows(read.shortcuts)
        #expect(rows == [
            "h: Focus left ⌘", "⇧left: Move left ⇧⌘", "0: Workspace 10 ⌘", "⇧backslash: Switch workspace slot 2 ⇧⌘",
            "pageup: Toggle shell widget my.clock ⌘",
        ])
        // Hyper, the right ⌘, the mouse, F13, Open settings, and Redo. Undo's key is taken.
        #expect(menu.hiddenCount == 6)
        #expect(read.shortcuts.first { $0.title == "Focus column 2" }?.modifiers == [.control, .option, .shift, .command])
    }

    // MARK: Never a guess

    @Test func settingsKeyPathCannotFollowAreRefused() {
        let aeroSpace: [(String, String)] = [
            ("not json", ""), (#"{"service":{}}"#, ""),
            (Self.aeroSpace, "[key-mapping]\npreset = 'dvorak'"), (Self.aeroSpace, "key-mapping.key-notation-to-key-code = { q = 'w' }"),
        ]
        for (json, toml) in aeroSpace {
            #expect(throws: WindowManagerReadError.self) { try AeroSpaceShortcuts.read(modes: json, settings: TOMLDocument(toml)) }
        }
        for toml in [
            "[shortcuts]\nmodifier = \"alt", "[shortcuts]\nmodifier = \"alt+shift\"", "[shortcuts]\nnew_setting = 1",
            "[shortcuts.bindings]\n\"alt+volumeup\" = \"float\"", "[shortcuts.bindings]\n\"alt+h\" = \"float\"\n\"opt+h\" = \"pin\"",
        ] {
            #expect(throws: WindowManagerReadError.self, "\(toml)") { try SpacemanShortcuts.read(settings: TOMLDocument(toml)) }
        }
        let row = #"{ id = "focus.left", binding = "Option+H" }"#
        for (luau, line) in [
            // Worked out by code
            ("return {\n hotkeys = keys(),\n}", 2), ("return {\n hotkeys = { \(row),\n f() } }", 3),
            ("return { hotkeys = {\n{ id = \"focus.left\", binding = main .. \"+H\" } } }", 2),
            ("return { hotkeys = {\n{ id = \"focus.left\", binding = `{main}+H` } } }", 2),
            ("return { hotkeys = { \(row) } :: Keys }", 1), ("return { general = shared }", 1), ("return { general = { hotkeysEnabled = not quiet } }", 1),
            // Changed after it is written, or not a table at all
            ("local s = { hotkeys = { \(row) } }\ns.hotkeys = {}\nreturn s", 2), ("local s = {}\nlocal t = require(\"./t\")\nreturn s", 2),
            ("return other", 1), ("return {} .. x", 1), ("", 1), ("return {\n a = function() return 1, 2 end }", 2),
            // Broken, or refused by OmniWM too
            ("return {\n hotkeys = { \(row) }", 2), ("return { a = \"x\n\" }", 1), ("return { hotkeys = { \(row),\n\(row) } }", 2),
        ] {
            let error = #expect(throws: WindowManagerReadError.self) { try OmniWMShortcuts.read(settings: luau) }
            #expect(error?.errorDescription?.contains("line \(line) ") == true, "\(luau): \(error?.errorDescription ?? "")")
        }
        for luau in ["return { general = { hotkeysEnabled = false } }", "return { hotkeys = { { id = \"focus.left\", binding = \"Meta+H\" } } }"] {
            #expect(throws: WindowManagerReadError.self, "\(luau)") { try OmniWMShortcuts.read(settings: luau) }
        }
        #expect(TOMLDocument("a = 1\nb = \"\"\"\nc = [1, 2\n]\n").unreadableLines == [2])
    }
}
