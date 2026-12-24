---
layout: default
title: "Type Memorable Shortcut Paths"
description: "Use a layer for one key press without holding a modifier"
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/sequences/
---

# Type Memorable Shortcut Paths

Start with your [Leader key]({{ '/guides/leader-key/' | relative_url }}),
then type **N → H** to move the cursor one character left. Press **H**
again to type the letter. You can finish the entire shortcut before
the hints appear.

## Set up your first sequence

1. Go to **Settings → Rules**. Turn on **Leader Key** and choose a key.
   For a single tap, try **Right Control** if you can spare it.
2. Enable **Vim Navigation** so the Navigation layer has shortcuts.
3. Turn on **Sequences**, click **Customize…**, then choose
   **Add Preset → Navigation**.
4. Leave **N** under **Keys after Leader** and click **Save**.

```
Sequences
  Keys after Leader         [ N             ▾ ]
  Layer for the next key    [ Navigation    ▾ ]
  Sequence pause limit      ─────●──────────  500 ms
```

## Start a shortcut

- **Caps Lock, Right Control or Right Option** — Tap and release your
  Leader, then press **N → H**. This takes over the key’s usual function.
- **Space, Tab or Backtick** — Hold your Leader until Navigation activates,
  release it without pressing anything else, then press **N → H**.
  A quick tap still types the usual character. If you tap and then hold
  right away, the hold starts Navigation. To type two spaces, tap twice.
  Adjust **Leader hold delay** in **Settings → General** if needed.

You can also **hold Leader and press H** to move left directly. Using a
shortcut while holding Leader finishes the gesture. You can go right
back to typing.

Choose Leader once. Every path starts there. Changing it leaves the keys
inside your paths and Quick Launcher’s own shortcuts alone. Turning off
Leader or Sequences, or removing the last path, stops Leader from starting
a sequence.

## Pick a path and a layer

Use **Add Sequence** to name a shortcut, choose one to five keys in order,
and select a layer with enabled mappings. The last key in the sequence
activates that layer. The next key uses it once. If you change your mind,
wait five seconds and the layer clears.

To turn off a layer you use in a sequence, first change or delete that
sequence. KeyPath checks that every destination still has mappings.

Paths can share their first keys. For example, **G → N** and
**G → W** can coexist. Adding **G** on its own would make both
longer paths unreachable, so the editor asks you to change it.

## See which keys come next

Type the whole path as fast as you like. If you finish before the hints
appear, KeyPath runs the shortcut without opening a window.

Pause after Leader to see the keys you can press next. With the Navigation
and Window Management presets, the first choices look like this.

```
  N   Navigation    ›
  W   Windows       ›
```

A chevron means there’s another list. Press **N** to see the Navigation
keys, then **H** to move left. To change what H does, edit the Navigation
mappings in **Settings → Rules**. Handwritten choices without a name
appear as **From config**.

To browse without memorizing keys, press an arrow during the sequence.
The list appears immediately.

- **↓** and **↑** select a choice and wrap at the ends.
- **→** enters a list. **←** goes back and restores your selection.
- **Return** opens the selected list or runs the selected shortcut.
- **Esc** cancels and closes the list.

A key you already mapped keeps its action. Type chords directly.
Arrow navigation gives you up to 30 seconds of idle time to look around.
The list gently fades when time runs out.

**Settings → General → On-Screen Hints → Show next keys when I pause**
is on by default. Turn it off to use typed sequences without hints or
arrow navigation. You can also change this from the menu bar.
**Show hints after** only changes how long KeyPath waits to show the list.

## Set the pace

Start with **500 ms**. The timer starts when you release Leader and
restarts after each matching key. If you need more time, raise the
**Sequence pause limit** up to 2 seconds. The minimum is 300 ms.
An unmatched key or a pause beyond the limit cancels the incomplete
sequence. The keys you entered stay out of the current app. Start again
with Leader.

## Keep handwritten shortcuts

While the editor has at least one active path, Leader recognizes your
handwritten paths too. Keep their definitions and virtual keys together
at the end of the file. KeyPath leaves them there when you edit or delete
a sequence in the visual editor. If a path conflicts or KeyPath can’t
preserve the file safely, the save stops and the existing file stays intact.

## Related guides

- [Choose Your Leader Key]({{ '/guides/leader-key/' | relative_url }})
- [Press Two Keys at Once]({{ '/guides/chords/' | relative_url }})
- [What You Can Build]({{ '/guides/use-cases/' | relative_url }})
