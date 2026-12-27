# Learning an app's shortcuts through the Leader Key

The long-term aim is for KeyPath to help someone learn the keyboard shortcuts of the apps they already
use. Tiling window managers come first. This is separate from KeyPath's own Window Snapping.

## Decided with Micah on December 26, 2026

- Start with AeroSpace, Spaceman, OmniWM and Sunrise.
- Show a window manager's menu only while that app is running.
- Show the shortcuts the app really has: its defaults plus the person's own changes.
- Keep the menu as consistent as possible from one app to the next.
- Read and display only. Editing an app's config from KeyPath may come later.
- Public builds leave it out until (a) turning it on finds conflicting shortcuts and helps the person resolve them,
  and (b) Micah has used it with a real window manager for a while. Micah's own Mac keeps it. How that works is in
  [the 1.7 plan](keypath-1.7.md#held-back-from-the-public-release).

## Proposed

- The menu key is the app's own shortcut without its main modifier. AeroSpace's Option-H is H in the menu and
  Option-Shift-H is Shift-H. These apps share most of their defaults, so the menus match each other without a
  second set of keys to learn.
- Every action also shows the app's full shortcut, so using the menu teaches it.
- KeyPath rebuilds the rules when the app opens or quits. The engine never holds a menu for an app that isn't
  running, so a menu key can't send a stray shortcut to another app.
- Choosing an action presses that shortcut. A stand-in app that registers the same shortcuts received them on the
  Mini. **Not tested yet:** the real AeroSpace, Spaceman and OmniWM.
- No AI. Each app gets a small reader that turns its config into one shared list of actions: focus, move,
  go to workspace, send to workspace, resize, layout, float, full screen. Anything else is listed under
  the app's own name for it.
- Ask before reading a config file for the first time.
- If a config can't be read, say so. Never show defaults as if they were the person's shortcuts.

## What each app offers

From each project's documentation, and from the copies on the Mini where noted.

| App | Where its shortcuts are | What a reader needs |
| --- | --- | --- |
| AeroSpace (`bobko.aerospace`, 0.22.2-Beta on the Mini) | `aerospace config --get mode --json` while it runs | Little: the app reports what it has loaded, as `{"main": {"binding": {"alt-h": "focus left"}}}`. Each value is one string, with several commands joined by `; `, `&&`, `\|\|` or `\|`. The `key-mapping` setting is only in the file. `mode service` is one row, because AeroSpace handles the next key itself |
| Spaceman (`anomaly.spaceman`, 0.3.11 on the Mini) | `~/Library/Application Support/Spaceman/config.toml`, changes only | A table of the built-in shortcuts, plus `modifier`, `[shortcuts.bindings]` and `defaults = false`. Micah's modifier is Control-Option-Command, not the default Option |
| OmniWM (`com.barut.OmniWM`, source at 0.9.7) | `~/.config/omniwm/settings.luau`, or under `$XDG_CONFIG_HOME`: a `hotkeys` list with an `id` and `binding` for every action. OmniWM writes it at first launch, from 0.9 on | A reader for plain Luau tables. A list the person supplies is complete, so the built-in shortcuts count only when the file has no list |
| Sunrise | Not found in two web searches | A link from Micah |

## Built for AeroSpace, Spaceman and OmniWM

- Leader → Z. No built-in rule used Z there, and a rule of the person's own that does is handled as any other clash.
- The saved rule is empty. `WindowManagerMenu.filling` adds the running app's keys to the generated config only.
  A config written by the command line tool has no menu, so KeyPath adds it back after the reload.
- These apps run without a Dock icon, and macOS posts no launch notification for such apps. KeyPath watches the
  list of running apps instead.
- Shift would close the menu before H arrived, so the menu keeps itself open while Shift or Control is down.
- Spaceman's built-in shortcuts come from its source at 0.3.11. Another version gets a note in the settings.
- A new app is one more `WindowManagerReader` and its parser.
- OmniWM's reader comes from its documentation and source, not a running copy. OmniWM is GPL-2.0, so KeyPath uses its
  action IDs, key names and file format, and none of its code. An action KeyPath has no shared name for is listed by
  its ID in words: `toggleSplit` is "Toggle split". Names say width and height as for OmniWM's usual horizontal strip.
- With OmniWM's own shortcuts the menu has 65 actions on 41 lines. Four are not shown: next and last display
  (Control-Command), and undo and redo (Option-Command).

Not covered:

- AeroSpace's other key-mapping presets, and Spaceman on a keyboard layout that isn't US. Both say so in the settings
  instead of showing a menu.
- An OmniWM `settings.luau` that works out its shortcuts with code. It says so, with the line, and shows no menu.
- OmniWM's `init.luau`, which is a program and can add or replace shortcuts. When there is one, the settings say so
  beside the menu.
- OmniWM's prefix and window-mode keys, its Community recipes, shortcuts pinned to a right-hand modifier, and mouse buttons.
- Which OmniWM layout is active. Some actions work only in Niri or only in Dwindle, and the menu lists both.
- Sunrise, until Micah has a link.

## Finding conflicts, before the public release

Built on December 27; not yet used by Micah, and not yet tried with a real window manager running.

On Micah's Mac, Spaceman's Move left (Control-Option-Shift-Command-H) also opened Dia. KeyPath had no
such rule, so the shortcut belongs to another app.

- Turning the menu on never waits for clashes. The page lists them under the status, and looks again whenever
  a rule, the window manager's settings or the page changes.
- KeyPath checks macOS's own keyboard shortcuts and the shortcuts its enabled rules send. Each clash offers
  Open Keyboard Settings or Turn Off Rule, and Leave Out of Menu.
- It can't see shortcuts other apps hold. Registering Micah's one exclusively reported it as free. So when the
  person has a Hyper key, every menu shortcut on all four modifiers is listed as worth trying. Try It presses it
  once, only when asked, and the page asks "Did anything else happen?". No is remembered. Yes leaves it out.
- Left-out shortcuts stay listed with Put Back. The window manager keeps them; only the menu stops sending them.
- The page links to HotkeyClash for other apps' shortcuts. KeyPath uses none of its code.
