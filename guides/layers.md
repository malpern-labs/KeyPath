---
layout: default
title: "Layers"
description: "A whole second keyboard under your fingers — navigation, numbers, symbols, and more"
theme: parchment
header_image: header-layers.jpg
permalink: /guides/layers/
---

# Layers

You already know that a single key can do two things — tap for one action, hold for another. Layers take that idea and apply it to your *entire keyboard*.

Hold a trigger key and every key on your keyboard changes what it does. Release the trigger and everything goes back to normal. It's like having multiple keyboards stacked on top of each other, and you switch between them instantly.

You've actually been using layers your whole life. Every time you hold Shift, you're on a different "layer" — one where A types a, and another where A types A. KeyPath just lets you create as many of these as you want.

---

## You're already using one

If you followed the [Remapping guide]({{ '/guides/remapping/' | relative_url }}) and have Home Row Arrows installed, you've been using a layer without thinking about it:

```
  Base layer (normal):              Home Arrows layer (hold F):
  ┌───┬───┬───┬───┬───┐            ┌───┬───┬───┬───┬───┐
  │ Y │ U │ I │ O │ P │            │   │PgU│ ↑ │PgD│   │
  ├───┼───┼───┼───┼───┤            ├───┼───┼───┼───┼───┤
  │ H │ J │ K │ L │ ; │            │Hom│ ← │ ↓ │ → │End│
  └───┴───┴───┴───┴───┘            └───┴───┴───┴───┴───┘
```

Hold F → you're on the arrows layer. Release F → you're back on base. That's all a layer is.

---

## Read multiple actions on one key

The overlay shows actions from the layer in its header. Hover over a key with Tap/Hold or Tap Dance to read what each trigger does. The card works with Mapper closed and stays available when detailed key legends are hidden. The card appears while the overlay is awake and receiving pointer input. For example, a key can show **A** for tap and a purple **⌘** in the upper-right corner for hold. The ✦ glyph means Hyper, which the hover card spells out.

Tap Dance puts additional tap outputs along the bottom edge, starting on the left. Two additional outputs go in the corners. Three also use the middle. The keycap shows up to four actions when there’s room. Smaller keys show fewer actions, and the hover explanation lists every tap step. To use the simpler keycap layout, set **Keys with several actions** to **Fewer** under Settings → On Screen.

---

## How layers work

Every layer is a complete keyboard layout. When you activate a layer, KeyPath looks up what each key should do on *that* layer. Keys you haven't assigned on the layer fall through to the base layer — so your whole keyboard doesn't go blank, only the keys you've defined change.

```
  ┌─────────────────────────────────────────┐
  │  Layer: home-arrows                      │
  │  Only 8 keys defined — everything else   │
  │  falls through to base layer             │
  └─────────────────────────────────────────┘
                    ▲
                    │ hold F
                    │
  ┌─────────────────────────────────────────┐
  │  Layer: base                             │
  │  Your normal keyboard — all keys active  │
  └─────────────────────────────────────────┘
```

This means you can define a layer with just the keys you care about. Letters you don't remap still type normally.

---

## The layers that ship with KeyPath

KeyPath includes several layer packs you can turn on in **Settings → Rules**. Each one gives you a purpose-built layer activated by a trigger key.

### Hold a key to use your own layer

In the overlay's **Key Mapper**, use the layer picker to create a layer and assign its keys. For example, assign H, J, K, and L to Left, Down, Up, and Right Arrow. Then select **Base**, click **F**, choose **Hold** under the input key, and choose **Go to Layer** from the output menu. Pick your layer.

Tap F to type `f`. Hold F to use the arrow keys, then release F to return to Base. If F already has a Hold action, KeyPath shows the old and new actions before you replace it. The confirmation also tells you if replacement turns off an existing rule collection.

### Hold-activated layers (direct from base)

These activate by holding a single key on the base layer:

| Layer | Trigger | What it does |
|-------|---------|-------------|
| **Home Row Arrows** | Hold F | Arrow keys, Home/End, Page Up/Down on IJKL |

### Leader-activated layers (hold Space, then a key)

These use a two-step activation: hold Space (the Leader key) to enter the navigation layer, then press another key to enter a specific sub-layer. This keeps the base layer clean — Space activates one hub, and from there you branch out.

| Layer | Activation | What it does |
|-------|-----------|-------------|
| **Vim Navigation** | Hold Space | Arrows on HJKL, copy/paste, undo, find |
| **Numpad** | Space + ; | Right hand becomes a number pad |
| **Symbol** | Space + S | Programming symbols under home row |
| **Function** | Space + F | F-keys on right hand, media on left |
| **Window Snapping** | Space + W | Tile windows to halves, corners, screens |
| **Window Manager Shortcuts** | Space + Z | AeroSpace's, OmniWM's or Spaceman's own shortcuts, while it's running |
| **Mission Control** | Space + M | Expose, desktops, notification center |

### Turning on a layer pack

1. Open **Settings → Rules**
2. Find the layer pack you want (e.g., Numpad)
3. Turn on its switch

The layer is immediately available. Hold the trigger keys to activate it.

See the [Packs & Layers catalog]({{ '/guides/packs/' | relative_url }}) for details on every available layer.

---

## The overlay shows you where you are

The keyboard overlay updates in real time as you switch layers. When you hold a trigger key, the overlay shows the current layer's key assignments — so you always know what each key does right now.

This is especially useful when you're learning a new layer. Keep the overlay visible and glance at it while you build muscle memory.

---

## Understanding the Leader key

Most layer packs use Space as the "Leader" — the gateway to all your layers. Here's why:

- **Space is the biggest key on your keyboard.** Easy to hold with either thumb.
- **Tap Space and it types a space.** Normal typing isn't affected.
- **Hold Space and you enter the navigation hub.** From there, press another key to reach a specific layer.

```
  Tap Space → types a space (normal)

  Hold Space → navigation layer (arrows, copy, paste, undo)
  Hold Space + ; → numpad layer
  Hold Space + S → symbol layer
  Hold Space + F → function/media layer
  Hold Space + W → window snapping layer
  Hold Space + M → mission control layer
```

This two-step design means you only "use up" one key (Space) on the base layer, but you get access to six or more layers through it.

Choose a different [Leader key]({{ '/guides/leader-key/' | relative_url }})
in **Settings → Rules → Leader Key**. You can also
[link a layer to a shortcut]({{ '/guides/sequences/' | relative_url }}).
For example, link Navigation to **N**. Hold and release Space on its own,
then type **N → H** to move left once.

---

## When layers depend on each other

A key that opens the Function layer is useful only when something supplies
Function-layer actions. KeyPath checks these relationships when you turn rules
on, edit them, or turn them off. If a change would leave a layer key with
nothing useful behind it, KeyPath identifies the affected keys and offers a
safe choice.

See **[Make Rules Work Together]({{ '/guides/conflict-resolution/' | relative_url }})**
for each warning and what its buttons do.

---

## Creating your own layer

The layer packs cover the most common use cases, but you can create custom layers too.

### From the command line

```bash
# Create a layer
keypath-cli layer create media

# Add keys to it
keypath-cli rule add j --action '{"keystroke":{"key":"vold"}}' --layer media
keypath-cli rule add k --action '{"keystroke":{"key":"volu"}}' --layer media
keypath-cli rule add l --action '{"keystroke":{"key":"pp"}}' --layer media

# List your layers
keypath-cli layer list
```

### What makes a good custom layer?

The best layers share a few traits:

- **One clear purpose** — "this layer is for window management" not "this layer has some stuff on it"
- **Muscle memory mapping** — put related actions on keys that make spatial sense (arrows in a cluster, not scattered)
- **Few keys defined** — only assign the keys you need. Everything else falls through to base, so you can still type normally

---

## What's next?

You now understand the three fundamentals: [remapping]({{ '/guides/remapping/' | relative_url }}) a key, giving one key [two jobs]({{ '/guides/tap-hold/' | relative_url }}), and switching between entire [layers](#). Everything else in KeyPath is a specific application of these ideas.

**[Home Row Mods]({{ '/guides/home-row-mods/' | relative_url }})** — The most popular advanced technique. Your home row keys become modifiers when held — every shortcut stays under your fingers.

**[Packs & Layers]({{ '/guides/packs/' | relative_url }})** — Browse the full catalog of installable layer packs.

**[Vim Navigation]({{ '/guides/vim-navigation/' | relative_url }})** — The foundation layer pack. Hold Space for arrows, editing, and more.

**[Keyboard Concepts]({{ '/guides/concepts/' | relative_url }})** — Chords, tap-dance, sequences, Hyper key — the techniques that build on top of layers.
