---
layout: default
title: "Learn Your Window Manager's Shortcuts"
description: "See and use AeroSpace's, OmniWM's or Spaceman's own shortcuts from the Leader Key"
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/window-manager-shortcuts/
---


# Learn Your Window Manager's Shortcuts

AeroSpace, OmniWM and Spaceman arrange your windows from the keyboard, once you know the shortcuts. KeyPath can list the ones you have set up, let you use them from the list, and show the full shortcut beside each, so you soon won't need it.

This is separate from [Window Snapping]({{ '/guides/window-management/' | relative_url }}), which is KeyPath's own way to place windows.

---

## Turn It On

1. Open **Settings → Rules**
2. Turn on **Window Manager Shortcuts**

Turning it on lets KeyPath read your window manager's settings file on this Mac. KeyPath never changes that file. If you have no Leader key yet, KeyPath offers to add one.

---

## Use the Menu

1. Open AeroSpace, OmniWM or Spaceman
2. Hold your Leader key (Space by default) and press **Z**
3. Press a key from the list

The menu key is the app's own shortcut without the modifier that most of its shortcuts share. In AeroSpace and OmniWM that's usually Option:

| In the app | In the menu | What it does |
|------------|-------------|--------------|
| ⌥H | H | Focus left |
| ⌥⇧H | ⇧H | Move left |
| ⌥3 | 3 | Workspace 3 |

If you show the keyboard on screen, each key says what it does: ← for focus left, a boxed arrow for move left, 3 for workspace 3. The Shift action is in the corner. The full shortcuts are in the shortcut list. If you have that turned off, **Window Manager Shortcuts** in Settings offers to turn it on.

When you're ready, skip the menu and press the full shortcut.

Numbered workspaces share one line in the list, such as **1–0** for workspaces 1 to 10. OmniWM's numbered columns do too.

The menu is there only while the app is running. If more than one is running, you get the one you opened last. When you change your shortcuts, the menu follows.

---

## If Something Is Missing

Open **Window Manager Shortcuts** in **Settings → Rules**. It says which app KeyPath found, how many shortcuts are in the menu, and how many it couldn't include.

- **Not shown.** A shortcut that uses a different modifier, Escape, or a number pad key can't go in the menu. It still works in the app.
- **Can't read the shortcuts.** KeyPath says why, and shows no menu rather than guess.
- **AeroSpace** needs its command line tool, `aerospace`, which Homebrew installs with the app. Another key-mapping preset, such as Dvorak, isn't supported yet.
- **Spaceman** needs a US keyboard layout for now. KeyPath knows the built-in shortcuts of Spaceman 0.3.11, and tells you if you have another version.
- **OmniWM** needs version 0.9 or later, which keeps its shortcuts in `settings.luau`. KeyPath reads shortcuts written out in full, as OmniWM's own Settings window writes them. If your file works them out with code, KeyPath says so and shows no menu. It can't read `init.luau`: shortcuts you add there aren't in the menu, and one that replaces a shortcut from Settings makes that menu key do what `init.luau` says. Some actions work only in OmniWM's Niri or Dwindle layout, and the menu lists them in both.
