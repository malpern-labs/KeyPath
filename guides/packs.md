---
layout: default
title: "Packs & Layers"
description: "Browse KeyPath's pack catalog — installable keyboard features you can add with one click"
theme: parchment
header_image: header-packs.jpg
permalink: /guides/packs/
---

# Packs & Layers

Packs are pre-built keyboard features you turn on in **Settings → Rules**. Each one adds a specific capability — a new layer, a key behavior, or an integration. Turn one on, customize it to fit your workflow, and turn it off if it's not for you.

To see them, choose **Settings...** from the KeyPath menu bar icon and open **Rules**. Search by name, use the switch beside a pack to turn it on or off, or click its name for details and options.

---

## Getting Oriented

Most packs are standalone — install one and it works immediately. Some build on each other:

- **Vim Navigation** is the foundation for layers. It makes Space your Leader key — hold Space, then press another key to access a layer (arrows, window snapping, numpad, etc.)
- **Layer packs** (Numpad, Symbol, Function, Mission Control) require a Leader key, which Vim Navigation provides by default
- **Caps Lock Remap** frees up your Caps Lock for more useful duties, and pairs well with almost everything

A good starting point for most people: install **Caps Lock Remap** and **Vim Navigation**, then explore from there.

### Keep your existing shortcuts

If installation opens a conflict preview, check **Skip** next to an incoming
binding to keep the existing shortcut and install the other bindings. Where
available, you can also turn off the conflicting rule or switch packs.

---

## Productivity

### Caps Lock Remap

> KeyPath automatically prepares Caps Lock on every compatible
> connected keyboard. This reserves F18.
> See [behavior and limitations]({{ '/guides/driverless-caps-lock/' | relative_url }})
> before relying on these recipes.

Make Caps Lock actually useful. Tap it for a quick action (Escape, Delete, Hyper, or [Caps Word]({{ '/guides/remapping/' | relative_url }}#caps-lock--caps-word), which types one word in capitals). Hold it for a modifier (Hyper, Control, Shift, or Meh). Pick your preferred combo in the pack settings.

Pairs well with everything — most users install this first.

### Escape Remap

Move Escape to a closer key like Caps Lock or Backtick. Useful if you've given Caps Lock a different job with the Caps Lock Remap pack.

### Delete Enhancement

Forward-delete, delete-word, and delete-to-line-start without reaching. Hold your Leader key + Delete for the enhanced variants. Regular Delete still works normally. Requires Vim Navigation.

### Backup Caps Lock

Press both Shift keys together to toggle Caps Lock. Handy when you've remapped Caps Lock to something else and occasionally still need it.

### Quick Launcher

Hold Hyper (or Leader + L), press a letter to launch an app or open a URL. Drag apps onto keys to assign them — the overlay shows your assignments visually.

Works standalone (via Hyper) or as part of the Vim Navigation layer system.

[Full guide &rarr;]({{ '/guides/quick-launcher/' | relative_url }})

### Leader Key

Choose which physical key activates your layers — Space (default), Caps Lock, Tab, or Backtick. This is the master switch for Vim Navigation and every layer pack that builds on it.

[Full guide &rarr;]({{ '/guides/leader-key/' | relative_url }})

### Chord Groups

Press two adjacent keys simultaneously for instant actions — no modifier keys needed. Includes presets like S+D for Escape, D+F for Enter, J+K for Up, and more. Inspired by Ben Vallack's chording approach.

[Full guide &rarr;]({{ '/guides/chords/' | relative_url }})

---

## Navigation

### Home Row Arrows

Hold F for arrow keys under your right hand — I/J/K/L in an inverted-T layout that matches your physical arrow keys. Plus Home, End, Page Up, and Page Down on surrounding keys. Tap F normally to type.

Installed by default. This is the simplest way to navigate text without leaving the home row. Conflicts with Home Row Mods (both use F as a hold key) — use one or the other.

[Full guide &rarr;]({{ '/guides/remapping/' | relative_url }})

### Vim Navigation

Hold Space to enter a navigation layer: H/J/K/L become arrow keys, Y/P are copy/paste, U is undo, / is find. Release Space to type normally. This is the foundation pack — most other layer packs build on top of it.

Even if you've never used Vim, the arrow key layout is worth learning. Your fingers never leave the home row.

[Full guide &rarr;]({{ '/guides/vim-navigation/' | relative_url }})

### Home Row Navigation System

A complete navigation system inspired by keyboard minimalist [Ben Vallack](https://www.youtube.com/@BenVallacksKeyboards). Hold an index finger key to transform your keyboard into a navigation surface, with modifiers on the top row so nothing competes for space.

Installs three coordinated collections: Navigation Layer, Top-Row Modifiers, and Index-Finger Layer Toggles. This is an opinionated alternative to the default Vim Navigation — use one or the other, not both.

[Full guide &rarr;]({{ '/guides/vallack-nav/' | relative_url }})

### Window Snapping

With **Leader Key** activation, use Vim Navigation’s Leader key (Space by default), then W. With **Quick Launcher** activation, hold Hyper and press W. In the Standard layout, press L or R for the left or right half, or U, I, J or K for a corner.

Window Snapping uses the same macOS permission you granted in Setup.

[Full guide &rarr;]({{ '/guides/window-management/' | relative_url }})

### Window Manager Shortcuts

If you use AeroSpace, OmniWM or Spaceman, Leader then Z lists that app's own shortcuts while it is running. KeyPath reads the app's settings file and never changes it.

[Full guide &rarr;]({{ '/guides/window-manager-shortcuts/' | relative_url }})

### Mission Control

Exposé, Show Desktop, Notification Center, and desktop switching — each one key away. Hold Space + M for Mission Control. Comma and period switch desktops. Requires Vim Navigation.

### Fast Navigation

Arrow keys and Delete at 3x speed. Regular typing stays steady so you don't get accidental repeats. Great for scrolling through code, navigating spreadsheets, and editing long documents.

[Full guide &rarr;]({{ '/guides/key-repeat-control/' | relative_url }})

---

## Layers

### Numpad

Your right hand becomes a number pad (U/I/O = 7/8/9, J/K/L = 4/5/6, M/comma/period = 1/2/3, N = 0). Left hand gets operators (+, −, ×, ÷, Enter). Hold Space + semicolon to activate.

Great for spreadsheets, calculators, and CSS without reaching for the number row. Requires Vim Navigation.

[Full guide &rarr;]({{ '/guides/numpad-layer/' | relative_url }})

### Symbol

Programming symbols under your home row — brackets, operators, and the shifted number row. Hold Space + S to activate. Choose from preset layouts. Requires Vim Navigation.

[Full guide &rarr;]({{ '/guides/symbol-layer/' | relative_url }})

### Function

Use your right hand for F1–F12 and your left for playback, volume and brightness. With Vim Navigation and Function enabled, hold Space, tap F, then tap M for F1. Release Space to return to typing.

[Full guide &rarr;]({{ '/guides/fun-layer/' | relative_url }})

---

## Ergonomics

### Home Row Mods

Tap a home row key to type its letter or hold it as a modifier. Check your assignments in Home Row Mods. On the default US layout, pause after typing, hold **J** with your right hand and tap **C** with your left to copy. Release **J**. To paste, hold **J** and tap **V**.

This is one of the most powerful features in KeyPath, but it takes some adjustment. The hold timing slider helps you find the sweet spot between accidental triggers and comfortable activation.

[Full guide &rarr;]({{ '/guides/home-row-mods/' | relative_url }})

### Auto Shift Symbols

Hold any symbol key slightly longer to type its shifted variant — tap hyphen for `-`, hold for `_`. Tap apostrophe for `'`, hold for `"`. No Shift key needed.

[Full guide &rarr;]({{ '/guides/auto-shift/' | relative_url }})

---

## Fun

### Typing Sounds

Make your keyboard sound like a mechanical keyboard. Choose from five switch profiles — Cherry MX Blue (clicky), Cherry MX Brown (tactile), Cherry MX Red (linear), NK Cream (thocky), or Bubble Pop (playful). Each profile plays authentic audio samples on every keypress.

Open the keyboard overlay's side panel, click the speaker icon (**Typing Sounds**) and pick your profile. It's built in, so there's no pack to turn on.

---

## Integrations

### KindaVim

Shows your [KindaVim](https://kindavim.app) mode (Normal, Insert, Visual) in the keyboard overlay header. The overlay adapts automatically — Vim key hints in Normal mode, clean keyboard in Insert mode.

Display only — no key remapping. Requires the KindaVim app.

[Full guide &rarr;]({{ '/guides/kindavim/' | relative_url }})

### Keystroke History

A live timeline of every keypress, tap-hold decision, and layer change. Useful for tuning timing, debugging remaps, and understanding what Kanata is actually doing with your keystrokes.

Display only — no key remapping.
