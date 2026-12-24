---
layout: default
title: "Choose Your Leader Key"
description: "Choose one key for navigation and shortcut paths."
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/leader-key/
---


# Choose Your Leader Key

Choose one key for Navigation and [shortcut paths]({{ '/guides/sequences/' | relative_url }}).
Leader is off until you enable it in **Settings → Rules → Leader Key**.
Space is the initial choice.

## How to use it

With Vim Navigation enabled, **hold Leader and press H** to move the
cursor left. You can also reach a deeper layer, such as **S** for symbols
or **F** for function keys.

Prefer one key at a time? Open **Sequences → Edit Tree…** and add **Navigation**.
Tap a dedicated Leader such as Right Control, then type **N → H**.
If you use Space, Tab or Backtick instead, hold it and release it on its
own to start the path. This keeps quick taps available for typing.
Expand **N** to see and edit **H**. Changing this path leaves the
shortcut you use while holding Leader alone.

Leader opens a layer.
Hyper combines Control, Option, Command, and Shift into one modifier. Apps
rarely use all four together, so Hyper creates clean shortcuts that are unlikely
to conflict. Caps Lock Remap usually provides Hyper when you hold Caps Lock. A
rule may offer Leader or Hyper as its activation method.

---

## Your Options

| Key | Why you'd pick it |
|-----|-------------------|
| **␣ Space** (default) | Easiest thumb access. Tap for space, hold for layers. Most people start here. |
| **⇪ Caps Lock** | Tap to start a path if you have sequences. This replaces Caps Lock. |
| **⌃ Right Control** | Tap to start a path. Left Control stays available as a modifier. |
| **⌥ Right Option** | Tap to start a path. Left Option stays available for typing special characters. |
| **⇥ Tab** | Left pinky access. Tap for Tab, hold for layers. Good for Vim users who want Space untouched. |
| **` Backtick** | Upper-left corner. Rarely used in normal typing. Tap for backtick, hold for layers. |

---

## Changing It

1. Open KeyPath and click the gear icon to open the inspector panel
2. Go to the **Rules** tab
3. Find **Leader Key** in the list (look for the hand icon)
4. Enable **Leader Key** and choose your preferred key

The change takes effect immediately — all layers that use the Leader key update automatically. No need to individually reconfigure each pack.

---

## How It Affects Other Packs

If you choose Caps Lock, these shortcuts follow it wherever you’ve enabled their rules.

- **Vim Navigation**: Hold Caps Lock + H/J/K/L for arrows (instead of Space)
- **Window Snapping**: Hold Caps Lock → W → window actions
- **Numpad**: Hold Caps Lock → ; → number entry
- **Symbol**: Hold Caps Lock → S → programming symbols
- **Function**: Hold Caps Lock → F → F-keys and media
- **Delete Enhancement**: Hold Caps Lock + Delete for forward-delete
- **Mission Control**: Hold Caps Lock → shortcuts for Exposé, desktops

---

## Which Should You Pick?

### Space (default) — best for most people

Pros: Your strongest finger (thumb) does the work. Natural to hold while other fingers move.

Cons: Adds a tiny delay to typing spaces (the tap/hold threshold). Most people don't notice after a day.

### Caps Lock — best if you've already remapped it

Pros: Zero conflict with typing. Feels natural if you're used to Caps Lock as a modifier (Ctrl or Hyper). Dedicated key that you never accidentally press.

Cons: Left pinky does all the work. Slightly less ergonomic for extended layer use.

### Tab — best for Vim purists

Pros: Keeps Space completely normal. Left hand activates, right hand navigates. Familiar if you've used Leader in Vim/Neovim.

Cons: Tab key now needs a tap/hold distinction. Can conflict with tab-completion in some apps.

### Backtick — best for minimal disruption

Pros: Rarely used in normal typing (markdown/code aside). No conflict with common shortcuts.

Cons: Awkward reach from the home row. You'll need to hold an unusual key.

---

## Avoid overlapping shortcuts

Choose either **Caps Lock Remap** or **Caps Lock** as Leader. Each needs
the same physical key. To keep Caps Lock for Escape or Hyper, choose a
different Leader. Likewise, choosing Right Control or Right Option for
sequences replaces that key’s modifier function.

---

## Troubleshooting

### Changing the Leader doesn't seem to work

1. Make sure the Leader Key pack is **enabled** (toggled on)
2. Verify KeyPath's service reloaded (check for the green indicator)
3. Try disabling and re-enabling one of the dependent packs (like Vim Navigation)

### Space feels laggy after enabling

In **Settings → General → Leader Key**, **Leader hold delay** sets how long to hold the key to activate Navigation. Try **Medium** (200 ms) if **Long** (the 300 ms default) feels slow.

To see the shortcuts sooner, adjust **Show hints after** in **On-Screen Hints**. This leaves your typing speed and Leader timing alone.

### I want a key that's not in the list

Choose from Space, Caps Lock, Tab, Backtick, Right Control and Right Option in Rules.

---

## Next Steps

- **[Navigate Text Like a Keyboard Ninja]({{ '/guides/vim-navigation/' | relative_url }})** — The foundation layer that Leader activates
- **[Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }})** — Combine Leader layers with home row modifiers
- **[One Key, Multiple Actions]({{ '/guides/tap-hold/' | relative_url }})** — A glossary of KeyPath timing controls
- **[Keyboard Concepts]({{ '/guides/concepts/' | relative_url }})** — Background on layers and momentary activation
- **[Back to Docs](https://malpern.github.io/KeyPath/docs)**
