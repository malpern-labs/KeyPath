# Learning an app's shortcuts through the Leader Key

The long-term aim is for KeyPath to help someone learn the keyboard shortcuts of the apps they already
use. Tiling window managers come first. This is separate from KeyPath's own Window Snapping.

## Decided with Micah on December 26, 2026

- Start with AeroSpace, Spaceman, OmniWM and Sunrise.
- Show a window manager's menu only while that app is running.
- Show the shortcuts the app really has: its defaults plus the person's own changes.
- Keep the menu as consistent as possible from one app to the next.
- Read and display only. Editing an app's config from KeyPath may come later.

## Proposed

- Every action in the menu also shows the app's own shortcut, so using the menu teaches it.
- Choosing an action presses that shortcut. **Not tested yet:** whether each app responds to it.
- No AI. Each app gets a small reader that turns its config into one shared list of actions: focus, move,
  go to workspace, send to workspace, resize, layout, float, full screen. Anything else is listed under
  the app's own name for it.
- Ask before reading a config file for the first time.
- If a config can't be read, say so. Never show defaults as if they were the person's shortcuts.

## What each app offers

From each project's documentation, and from the copies on the Mini where noted.

| App | Where its shortcuts are | What a reader needs |
| --- | --- | --- |
| AeroSpace | `aerospace config --get mode --json` while it runs (output not checked yet) | Little: the app reports what it has loaded. The second "service" mode needs an extra step |
| Spaceman (`anomaly.spaceman`, 0.3.11 on the Mini) | `~/Library/Application Support/Spaceman/config.toml`, changes only | A table of the built-in shortcuts, plus `modifier`, `[shortcuts.bindings]` and `defaults = false`. Micah's modifier is Control-Option-Command, not the default Option |
| OmniWM | `~/.config/omniwm/settings.luau`, a `hotkeys` list of `id` and `binding`. Path and bundle ID (`com.barut.OmniWM`) not confirmed on a real copy | A reader for plain Luau tables. A file that computes values can't be read this way |
| Sunrise | Not found in two web searches | A link from Micah |
