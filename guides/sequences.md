---
layout: default
title: "Type Memorable Shortcut Paths"
description: "Use a layer for one key press without holding a modifier"
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/sequences/
---

# Type Memorable Shortcut Paths

To move the cursor one character left without holding a key, try the
Navigation preset. Tap your trigger, then Space, then N. Press H to move
left. The next H types normally.

## Set up your first sequence

1. Open **Settings → Rules** and enable the navigation mappings you want.
2. Find **Sequences**, turn it on, and click **Customize…**.
3. Choose **Add Preset → Navigation**.
4. Under **Start all sequences with**, pick a key you can spare. F17 works if your
   keyboard has it. Right Option and Right Control are also available.
   **The trigger replaces that key’s usual action.**
5. Check the layer and click **Save**.

```
Sequences
  Start all sequences with  [ F17           ▾ ]
  Key Sequence              [ Space ▾ ] → [ N ▾ ]
  Layer for the next key    [ Navigation    ▾ ]
  Sequence pause limit      ─────●──────────  500 ms
```

## Do I need the Leader key too?

No. Choose the gesture you prefer.

- **Hold Space and press H** with Vim Navigation enabled. Space is the
  default [Leader key]({{ '/guides/leader-key/' | relative_url }}).
  A normal tap still types a space. You can skip Sequences entirely.
- **Tap F17, let go, then type N and H** if you set the Navigation path
  to just **N**. F17 starts the sequence so typing **nh** on its own
  still works. This is useful if you prefer to press one key at a time.

The same trigger starts every path in this editor. Enter only the keys
that follow it in **Key Sequence**. The Space in the Navigation preset
is an ordinary step in the path. Remove it for the shorter version above.
Changing your Leader key leaves these paths and Quick Launcher alone.

## Pick a path and a layer

Use **Add Sequence** to name a shortcut, choose one to five keys in order,
and select a layer with enabled mappings. The last key in the sequence
activates that layer. The next key uses it once. If you change your mind,
wait five seconds and the layer clears.

To turn off a layer you use in a sequence, first change or delete that
sequence. KeyPath checks that every destination still has mappings.

Paths can share their first keys. For example, **Space → N** and
**Space → W** can coexist. Adding **Space** on its own would make both
longer paths unreachable, so the editor asks you to change it.

## See which keys come next

Type the whole path as fast as you like. If you finish before the hints
appear, KeyPath runs the shortcut without opening a window.

Pause after Space to see the keys you can press next. For example,
add **Space → N** for Navigation and **Space → W** for Windows. KeyPath
groups them under Space automatically.

Screenshot — After pressing the trigger and Space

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

Start with **500 ms**. The timer starts when you tap the trigger and
restarts after each matching key. If you need more time, raise the
**Sequence pause limit** up to 2 seconds. The minimum is 300 ms.
An unmatched key or a pause beyond the limit cancels the incomplete
sequence. The keys you entered are suppressed. Tap the trigger to try again.

The pause limit applies to the trigger you picked here. A handwritten
`sldr` trigger follows Kanata’s own default timeout. Use an explicit
`(sequence 800 hidden-suppressed)` for an 800 ms pause on that trigger.

## Keep handwritten shortcuts

If you also edit the configuration file, the trigger recognizes your
handwritten paths too. Keep their definitions and virtual keys together
at the end of the file. KeyPath leaves them there when you edit or delete
a sequence in the visual editor. If a path conflicts or KeyPath can’t
preserve the file safely, the save stops and the existing file stays intact.

## Related guides

- [Choose Your Leader Key]({{ '/guides/leader-key/' | relative_url }})
- [Press Two Keys at Once]({{ '/guides/chords/' | relative_url }})
- [What You Can Build]({{ '/guides/use-cases/' | relative_url }})
