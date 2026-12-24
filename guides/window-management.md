---
layout: default
title: "Window Management"
description: "Tile, snap, and move windows with keyboard shortcuts — no mouse required"
theme: parchment
header_image: header-window-management.jpg
permalink: /guides/window-management/
---

# Window Management

Tile two windows side by side, move a window to another display or undo the last move from your keyboard.

---

## Try Window Snapping

1. Open **Settings → Rules** and turn on **Window Snapping**.
2. Check **Activation** in the pack settings. Enable [Vim Navigation]({{ '/guides/vim-navigation/' | relative_url }}) for **Leader Key** mode or [Quick Launcher]({{ '/guides/quick-launcher/' | relative_url }}) for **Quick Launcher** mode.
3. Open a resizable TextEdit window. Follow the activation hint to enter the window layer. For example, with Space as your Leader key in hold mode, hold Space and press W.
4. With the **Standard** shortcuts, press L to move the window to the left half of the screen. Release any held keys.

### Permission to move windows

Window Snapping uses the same macOS permission you granted in [Setup]({{ '/guides/installation-wizard/' | relative_url }}). If KeyPath reports missing access, choose **File → Set Up KeyPath…** and follow the instructions. Choose **Open System Settings** if offered and turn on **KeyPath** in the pane that opens. If macOS shows a separate **Accessibility** list, leave it unchanged.

## Standard shortcuts

The **Vim** convention uses different keys. Check the shortcuts shown in the pack settings if you change conventions.

| Key | Action |
|-----|--------|
| L | Left half |
| R | Right half |
| M | Maximize |
| C | Center at the current size |
| U | Top-left corner |
| I | Top-right corner |
| J | Bottom-left corner |
| K | Bottom-right corner |
| [ | Previous display |
| ] | Next display |
| , | Previous Space |
| . | Next Space |
| Z | Undo the last move |

Some windows have a fixed size. Moving between displays requires a second display. Moving between Spaces depends on macOS support.

---

## Using window actions from scripts and tools

You can trigger window positions from Terminal, Shortcuts, or any tool that can open URLs:

```bash
open "keypath://window/left"
open "keypath://window/right"
open "keypath://window/maximize"
open "keypath://window/center"
open "keypath://window/top-left"
open "keypath://window/next-display"
```

KeyPath asks for confirmation each time another app opens a window action link. This prompt is separate from the macOS permission in Setup. See the [Action URI Reference]({{ '/guides/action-uri-reference/' | relative_url }}) for the full list.

---

## App-Specific Keymaps

Beyond window management, KeyPath can detect which app is in the foreground and switch your key mappings automatically. Different apps get different shortcuts — no manual toggling.

### Creating app-specific rules

1. Open the **Custom Rules** tab in the inspector panel
2. Click **New Rule** (+ button)
3. Select an application from the app picker
4. Add key mappings for that app
5. Click **Save**

```
  ┌─────────────────────────────────────────────────────┐
  │  Custom Rules                                       │
  │                                                     │
  │  ┌────────────────────────────────────────────────┐ │
  │  │  EVERYWHERE (global rules)                     │ │
  │  │  caps_lock ──→ escape                          │ │
  │  └────────────────────────────────────────────────┘ │
  │                                                     │
  │  ┌────────────────────────────────────────────────┐ │
  │  │  🧭 SAFARI                                     │ │
  │  │  h ──→ left    j ──→ down                      │ │
  │  │  k ──→ up      l ──→ right                     │ │
  │  └────────────────────────────────────────────────┘ │
  └─────────────────────────────────────────────────────┘
```

When you switch apps, KeyPath tells Kanata to switch layers automatically. Your keyboard adapts instantly.

### Example: Vim navigation in Safari

A popular setup — use HJKL as arrow keys in Safari for keyboard-driven browsing:

1. Click **New Rule** and select **Safari** as the target app
2. Add mappings: H → Left, J → Down, K → Up, L → Right
3. Click **Save**

Now HJKL works as arrow keys in Safari. Switch to any other app and they go back to normal letters.

---

## Combining with other features

**Tile a newly opened window.** Launch Safari with Quick Launcher. If Window Snapping uses Leader Key activation and Standard shortcuts, use Leader → W → R to move the window to the right half.

**Vim Navigation + Window Snapping:** Navigate text with Space → HJKL, then Space → W to tile the window, all without lifting your hands.

**Undo a move.** Enter the window layer and press Z to return the window to its previous position.

---

## Troubleshooting

**Window snapping doesn't work:**
- Try a resizable window in TextEdit. If KeyPath reports missing access, [check the permission in Setup]({{ '/guides/installation-wizard/' | relative_url }}).
- Check **Activation** and the shortcut keys in the Window Snapping pack.
- Try `open "keypath://window/left"` in Terminal and confirm the action. If the Terminal window moves, check how you enter the window layer.

**App-specific rules don't activate:**
- Verify the app appears in your rules list
- Check that KeyPath is open and remapping is on
- Try switching away from the app and back
- Check **File → Logs…** for errors

---

## Related guides

- **[Packs & Layers]({{ '/guides/packs/' | relative_url }})** — Browse the full pack catalog
- **[Vim Navigation]({{ '/guides/vim-navigation/' | relative_url }})** — Enter the window layer with your Leader key
- **[Action URI Reference]({{ '/guides/action-uri-reference/' | relative_url }})** — All `keypath://window/` action types
- **[Quick Launcher]({{ '/guides/quick-launcher/' | relative_url }})** — Launch apps with one key
- **[Running Scripts]({{ '/guides/script-execution/' | relative_url }})** — Automate complex workflows
- **[Layers]({{ '/guides/layers/' | relative_url }})** — How layers and activation work

## External resources

- **[Rectangle](https://rectangleapp.com/)** — Dedicated window manager that pairs well with KeyPath shortcuts ↗
- **[Raycast Window Management](https://www.raycast.com/extensions/window-management)** — Raycast's built-in window tiling ↗
