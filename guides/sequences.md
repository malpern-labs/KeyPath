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
4. Under **Sequence trigger**, pick a key you can spare. F17 works if your
   keyboard has it. Right Option and Right Control are also available.
   **The trigger replaces that key’s usual action.**
5. Check the layer and click **Save**.

```
Sequences
  Sequence trigger          [ F17           ▾ ]
  Key Sequence              [ Space ▾ ] → [ N ▾ ]
  Layer for the next key    [ Navigation    ▾ ]
  Sequence pause limit      ─────●──────────  500 ms
```

The trigger starts every sequence you create here. Enter only the keys
that follow it in **Key Sequence**. Your usual Leader key and Quick Launcher
settings stay separate.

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

You can type the whole path without waiting for anything to appear.
For hints, open KeyPath’s menu bar menu and choose **While a Layer Is
Active → Show Shortcut List** or **Show Both**.

Pause partway through a path to see just the keys you can press next.
With **Space → N** and **Space → W**, pausing after Space shows **N** and **W**.
Handwritten paths appear in the same list. Once the list is visible,
each key updates it immediately. The sequence hints disappear when you
finish, cancel, or run out of time.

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
