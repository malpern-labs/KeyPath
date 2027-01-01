---
layout: default
title: "Remapping Keys"
description: "Change what any key does — from fixing one annoying key to redesigning your whole keyboard"
theme: parchment
header_image: header-remapping.jpg
permalink: /guides/remapping/
---

# Remapping Keys

Remapping means making a key do something different than what's printed on it. A key you never use becomes one you press constantly. An awkward reach becomes a comfortable press.

This is the most useful thing KeyPath does. If you've never remapped a key before, this guide will get you there in under a minute — and by the end, you'll see why people redesign their whole keyboard.

---

## The problem

You navigate text every day — moving the cursor through documents, emails, code, spreadsheets. Every time you reach for the arrow keys, your right hand leaves the home row:

```
                                          your hand has to
                                          travel here ──┐
                                                        ↓
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐      ┌───┐
  │   │   │   │   │   │   │   │   │   │   │      │ ↑ │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤  ┌───┼───┼───┐
  │   │   │   │ F │   │   │ J │   │   │   │  │ ← │ ↓ │ → │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘  └───┴───┴───┘
                  ↑                   ↑
            your left hand      your right hand
            stays here          has to leave
```

On a MacBook, those arrow keys are tiny. You look down to find them. You lose your place in the text. Then you move your hand back to the home row and find your position again. Dozens of times a day.

---

## Your first remap: Home Row Arrows

What if your right hand could stay on the home row and *still* have arrow keys?

**Home Row Arrows** turns F into a trigger. Tap F normally and it types "f". But hold F, and your right hand becomes arrow keys:

```
  Hold F, then press:

  ┌───┬───┬───┬───┐
  │   │ ↑ │   │   │     I = Up
  ├───┼───┼───┼───┤
  │ ← │ ↓ │ → │   │     J = Left, K = Down, L = Right
  └───┴───┴───┴───┘

  Plus: H = Home, ; = End, U = Page Up, O = Page Down
```

The arrow layout matches the physical arrow keys you already know — up is above down, left and right are on either side. No new layout to memorize.

### Try it now

KeyPath installs Home Row Arrows by default. If it's already running, try it:

1. Open any text editor or document
2. **Hold F** (don't release)
3. Press **J, K, I, or L** to move the cursor
4. **Release F** to go back to normal typing

That's it. Your hand never left the home row. No reaching, no looking down, no tiny arrow keys.

### Prefer Vim-style HJKL?

If you're a developer who already knows Vim's HJKL navigation, you can switch layouts in the pack settings:

1. Open **Settings → Rules**
2. Click **Home Row Arrows**
3. Choose **Vim-Style** from the layout picker

```
  Inverted-T (default):            Vim-Style:
  ┌───┬───┬───┬───┐               ┌───┬───┬───┬───┐
  │   │ ↑ │   │   │               │ ← │ ↓ │ ↑ │ → │
  ├───┼───┼───┼───┤               ├───┼───┼───┼───┤
  │ ← │ ↓ │ → │   │               │ H │ J │ K │ L │
  └───┴───┴───┴───┘               └───┴───┴───┴───┘
```

### If it's not on yet

1. Choose **Settings...** from the KeyPath menu bar icon
2. Open **Rules**
3. Find **Home Row Arrows** and turn on its switch

Or from the command line:

```bash
keypath-cli pack install home-row-arrows
```

---

## What just happened?

When you held F and pressed J, KeyPath told the [Kanata](https://github.com/jtroo/kanata) remapping engine to intercept the keypress and send Left Arrow instead. This happens at a level below your apps — every application on your Mac sees an arrow key, not the letter J.

```
  You press:        KeyPath intercepts:      Your Mac sees:
  ┌───┐ + ┌───┐     ┌───────────────┐       ┌───┐
  │ F │   │ J │  →   │    Kanata     │   →   │ ← │
  │   │   │   │      │    engine     │       │   │
  └───┘   └───┘      └───────────────┘       └───┘
  (hold)  (press)
```

When you release F, everything goes back to normal. F types "f" when tapped. J types "j" when tapped. The magic only happens when F is held.

Kanata is the open-source keyboard remapping engine that powers KeyPath. It runs under your account while KeyPath is open, so your remaps work across your apps and stop when you quit. KeyPath provides the visual interface; Kanata provides the engine.

---

## A simpler remap: one key becomes another

Home Row Arrows uses a powerful technique (tap-hold + a layer), but remapping can also be much simpler. You can make one key behave as another key — no holding required.

### Caps Lock → Escape

The most popular simple remap. Caps Lock sits in prime real estate next to the home row, but it's useless for most people. Escape is far away but you press it constantly — dismissing dialogs, canceling searches, exiting full-screen.

1. Open **Settings → Rules**
2. Click **Caps Lock Remap** and turn it on
3. Under **Tap**, choose **⎋ Escape**

Done. Tap Caps Lock to send Escape. Holding it sends Hyper unless you choose something else under **Hold**.

### Caps Lock → Caps Word

Caps Word types ONE WORD in capitals, then turns itself off. It is handy for
names like `MAX_RETRY_COUNT` or a single shouted word, without having to turn
Caps Lock back off.

1. In **Settings → Rules**, click **Caps Lock Remap**
2. Under **Tap**, choose **⇪ Caps Word**

Now tap Caps Lock and type. Letters come out in capitals, and `-` types as
`_`. Space, punctuation, Return, or a pause end it. Numbers, Backspace and the
arrow keys keep it on. Tap Caps Lock again to end it early.

```
  Tap ⇪, then type:  max-retry-count = 3
  You get:           MAX_RETRY_COUNT = 3
```

Open **Settings → Rules → Caps Word → Options** or choose **Caps Word** in **Caps Lock Remap**. The two triggers can be used together or separately:

- **Caps Lock tap**: use Caps Lock to start Caps Word. You can also set its tap action in **Caps Lock Remap**.
- **Both Shift keys**: press both physical Shift keys, release them, and type. Press both again to end Caps Word early. This is off by default and works even when Caps Lock Remap is off. If Backup Caps Lock uses the shortcut, KeyPath asks which action to keep.
- **Turns off after**: how long a pause ends it (1 to 10 seconds, default 3).
- **Hyphens become underscores**: turn this off to keep `-` as `-` (you get `MAX-RETRY-COUNT`).
- **Show indicator near the text cursor**: turn this on to see a small Caps Word badge where you type. The badge appears in editors that report the text cursor location and stays hidden in password fields.

Holding Caps Lock still does whatever you chose under **Hold**.
The keyboard overlay shows `⇪W` on the Caps Lock keycap when tapping it runs Caps Word.
Caps Lock and both Shift keys light up while Caps Word is on.

### Updates to built-in rules

New tap and hold choices appear automatically when they leave your shortcuts
intact. If an update would change a shortcut, open **Rules** and choose
**Review change** beside that rule. Compare **Current** and **With update**,
then choose **Keep Current** to leave your shortcuts as they are or **Apply
Update** to use the new behavior. KeyPath backs up your saved rules before
applying the update.

### Right Option → Forward Delete

Macs don't have a Forward Delete key (delete the character *after* the cursor). Right Option is right there and almost nobody uses it deliberately. Remap it:

```bash
keypath-cli rule add ralt del --apply
```

### More popular simple remaps

| Remap | Why |
|-------|-----|
| Caps Lock → Escape | Move Escape to the home row |
| Right Option → Forward Delete | Add the missing Forward Delete key |
| Right Control → Enter | Bring Enter closer to the home row |
| Right Command → Hyper | A modifier no app uses — free shortcut real estate |

---

## Change any key

You don't need a pack to change one key. Start from the key itself:

1. On the on-screen keyboard, right-click the key and choose **Remap**
2. Choose what you want it to do:
   - **Type another key**, then press that key or click it on the keyboard
   - **Press a shortcut**, such as ⌘C
   - **Open an app**
   - **Something different when held**, which keeps what the key does when tapped

KeyPath saves your choice straight away and offers **Undo**.

If the key already has a job, you see it in a sentence instead, such as "When tapped **Z**, when held **Left Option**". Click an underlined part to change it, or choose **Turn off**. When the key belongs to a pack such as Home Row Mods, the rest of the pack stays on. If the pack can't leave a key out, the button names the whole pack, such as **Turn off Vim Navigation**.

**More choices** has everything else: websites, folders, scripts, layers, Double Tap, Triple Tap and rules for one app.

---

## Seeing your remaps

The keyboard overlay shows you what every key does right now. Remapped keys are highlighted so you can always tell what's been changed.

To see or change what a key does, right-click it and choose **Remap**. The settings drawer opens with that key selected, even if the drawer was closed. With the drawer already open, a plain click selects a key too. If you ever forget what you've changed, the overlay is your map.

Under **More choices**, open the output menu to browse common keys or search for actions such as **Left Arrow**, **Copy**, or a known app. Use the arrow keys and Return to pick a search result, or Escape to dismiss the menu. Click the output keycap to record a shortcut or sequence.

---

## Undoing a remap

Changed your mind? Nothing is permanent:

- **Right after a change** — click **Undo** in the message before it goes away. On a pack's page, it also brings back what the pack replaced, such as your keyboard layout
- **Settings → Rules** — turn off the pack's switch
- **Overlay** — right-click the key and choose **Reset to Default** (shown for remaps you made on the current layer)
- **CLI** — `keypath-cli unmap caps`

Experiment freely.

---

### Edit a different layer

Open the overlay Mapper and choose a layer in the header. With the Mapper focused, press **Shift–Command–[** for the previous layer or **Shift–Command–]** for the next. The layer in the header is the one you’re editing. Your keyboard still uses its normal active layer in other apps.

When a single-key remap takes effect, the edited key briefly gets a green outline. With the overlay focused, use **Edit → Undo Remap** to restore the previous assignment, including a rule or collection the save disabled. If a newer edit conflicts with that restoration, KeyPath keeps the current rules.

### Rearrange assignments

Open the Mapper and select the layer you want to edit. Control-click a key with a supported assignment and choose **Swap Assignment…**, then select the second key. Press **Esc** to cancel. The two keys exchange their outputs in one edit.

Choose **Copy Assignment** to put an output on the Mac clipboard. Choose **Paste Assignment** on the destination key, which can be on another layer. **Edit → Undo** restores the previous assignments after a swap or paste.

You can also select a key in Mapper and use the same commands in the **Edit** menu. Mapper picks up assignments applied through the command-line tool with `--apply`.

Keystrokes, tap-hold, tap dance, macros, layer switches, and supported Mac actions retain their settings. Swap works on two explicit custom assignments. Paste can also assign an unmapped key. Chords are tied to multiple physical keys. Pack-managed rules, device overrides, scripts, and custom Kanata expressions are edited in their original settings.

## What's next?

You've seen two kinds of remapping — a simple key swap (Caps Lock → Escape) and a hold-activated layer (Home Row Arrows). That second one is the gateway to much more.

**[Tap-Hold]({{ '/guides/tap-hold/' | relative_url }})** — The technique Home Row Arrows uses. One key, two jobs: tap for one thing, hold for another. This is the second fundamental concept, and it unlocks everything else.

**[Layers]({{ '/guides/concepts/' | relative_url }})** — Home Row Arrows gave you one extra layer (arrows). Imagine having *several* — a numpad layer, a symbol layer, an app launcher layer. That's where the real power lives.

**[Browse the packs]({{ '/guides/packs/' | relative_url }})** — Pre-built features you turn on with one switch. Start with what's already on and explore from there.

---

## Quick reference

### Remaps from packs

| Pack | What it does |
|------|-------------|
| [Home Row Arrows]({{ '/guides/packs/' | relative_url }}) | Hold F for arrow keys on IJKL. Installed by default. |
| [Caps Lock Remap]({{ '/guides/packs/' | relative_url }}) | Tap: Escape (or Delete, Hyper, Caps Word). Hold: modifier. |
| [Escape Remap]({{ '/guides/packs/' | relative_url }}) | Move Escape to Caps Lock, Backtick, or Tab. |
| [Delete Enhancement]({{ '/guides/packs/' | relative_url }}) | Forward-delete, word-delete, and line-delete from Backspace. |
| [Backup Caps Lock]({{ '/guides/packs/' | relative_url }}) | Both Shift keys together → Caps Lock. |

### CLI remapping

```bash
keypath-cli rule add <from> <to> --apply  # Remap a key
keypath-cli unmap <from>                  # Remove a remap
keypath-cli pack install <name>           # Install a feature pack
keypath-cli pack uninstall <name>         # Remove a feature pack
keypath-cli rule list                     # See all active rules
```

### Common key names

| Key | Name in KeyPath |
|-----|----------------|
| Caps Lock | `caps` |
| Escape | `esc` |
| Delete/Backspace | `bspc` |
| Forward Delete | `del` |
| Right Option | `ralt` |
| Right Control | `rctl` |
| Right Command | `rmet` |
| Backtick | `grv` |

## App-specific edits and hand-written configurations

If KeyPath says your configuration was preserved, it could not safely reproduce
your current configuration from the rules in the visual editor. The attempted
app-specific edit has not been saved. Your configuration files remain unchanged.

This can happen with hand-written configurations, manual changes to generated
files, or stored rules that differ from the generated configuration. App-specific
editing requires an explicit conversion with a backup first. KeyPath does not
perform that conversion automatically. Keep using your existing configuration;
this editing limit does not stop it from running.
