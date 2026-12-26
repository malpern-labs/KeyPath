# Learning an app's shortcuts through the Leader Key

The long-term aim is for KeyPath to help someone learn the keyboard shortcuts of the apps they already
use. Tiling window managers come first. This is separate from KeyPath's own Window Snapping.

## Decided with Micah on December 26, 2026

- Start with AeroSpace, Spaceman, OmniWM and Sunrise.
- Show a window manager's menu only while that app is running.
- Show the shortcuts the app really has: its defaults plus the person's own changes.
- Keep the menu as consistent as possible from one app to the next.
- Read and display only. Editing an app's config from KeyPath may come later.
- Before this is offered in the public catalog, turning it on finds conflicting shortcuts and has the person
  resolve them.

## Proposed

- The menu key is the app's own shortcut without its main modifier. AeroSpace's Option-H is H in the menu and
  Option-Shift-H is Shift-H. These apps share most of their defaults, so the menus match each other without a
  second set of keys to learn.
- Every action also shows the app's full shortcut, so using the menu teaches it.
- KeyPath rebuilds the rules when the app opens or quits. The engine never holds a menu for an app that isn't
  running, so a menu key can't send a stray shortcut to another app.
- Choosing an action presses that shortcut. A stand-in app that registers the same shortcuts received them on the
  Mini. **Not tested yet:** the real AeroSpace and Spaceman.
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
| OmniWM | `~/.config/omniwm/settings.luau`, a `hotkeys` list of `id` and `binding`. Path and bundle ID (`com.barut.OmniWM`) not confirmed on a real copy | A reader for plain Luau tables. A file that computes values can't be read this way |
| Sunrise | Not found in two web searches | A link from Micah |

## Built for AeroSpace and Spaceman

- Leader → Z. No built-in rule used Z there, and a rule of the person's own that does is handled as any other clash.
- The saved rule is empty. `WindowManagerMenu.filling` adds the running app's keys to the generated config only.
  A config written by the command line tool has no menu, so KeyPath adds it back after the reload.
- Both apps run without a Dock icon, and macOS posts no launch notification for such apps. KeyPath watches the
  list of running apps instead.
- Shift would close the menu before H arrived, so the menu keeps itself open while Shift or Control is down.
- Spaceman's built-in shortcuts come from its source at 0.3.11. Another version gets a note in the settings.
- A new app is one more `WindowManagerReader` and its parser.

Not covered: AeroSpace's other key-mapping presets, and Spaceman on a keyboard layout that isn't US. Both say so
in the settings instead of showing a menu.

## Finding conflicts, before the public release

Not built. On Micah's Mac, Spaceman's Move left (Control-Option-Shift-Command-H) also opened Dia. KeyPath had no
such rule, so the shortcut belongs to another app.

- KeyPath can check its own rules and macOS's own shortcuts.
- It can't rely on macOS to find shortcuts held by other apps. Registering that one exclusively reported it as free.
- For the rest, consider asking the person to try a shortcut and say whether anything else happened.
- Any shortcut with all four modifiers deserves a warning when the person has a Hyper key.
