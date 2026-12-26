---
layout: default
title: "Browse Leader Shortcuts with Hints"
description: "Pause to see your next keys, browse the shortcut list with arrows, or type a whole path without waiting."
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/shortcut-hud/
---

# Browse Leader Shortcuts with Hints

Remember the first key but forget the rest? Start with your
[Leader key]({{ '/guides/leader-key/' | relative_url }}) and pause.
A small shortcut list, or **HUD**, shows only the keys you can press next.
If you already know the path, type it straight through. Actions run as
soon as you finish, even if the list never appears.

## Follow a path

This example uses the [Editing group]({{ '/guides/sequences/' | relative_url }})
and two linked layers. Press **↓** after Leader to bring up the list
immediately and select the first row. A chevron **›** means another
list is available.

<img src="{{ '/images/help/leader-hud-groups.png' | relative_url }}" width="293" alt="Screenshot of the shortcut HUD with Editing selected and chevrons beside Editing, Navigation and Window Management">

Press **E** to open Editing. Now the available keys are **C**, **V** and
**Z**. Press **C** to copy, or use the arrow keys to select an action.

<img src="{{ '/images/help/leader-hud-editing.png' | relative_url }}" width="237" alt="Screenshot of the Editing HUD showing C for Copy selected above V for Paste and Z for Undo">

To practice without copying or pasting anything, open
**Settings → Rules → Sequences → Edit Tree… → Try It**. Start with **E**
in practice. In other apps, start with Leader.

## Browse without memorizing the keys

| Key | What happens |
| --- | --- |
| **↓** or **↑** | Select the next or previous row. The selection wraps at the ends. |
| **→** | Open the selected group. |
| **←** | Go back one level and restore the previous selection. |
| **Return** | Open the selected group or run the selected action. If nothing is selected and the first row is an action, press Return once to highlight it and again to run it. |
| **Esc** | Cancel the path and close the list. |

You can switch between typing and browsing. Arrow navigation gives you
up to 30 seconds of idle time to look around. If you leave the list alone,
it fades away. A key with an explicit mapping keeps its action. Type
chords directly.

## Control when hints appear

Go to **Settings → On Screen** and click the **Shortcut List** picture. You can also turn hints
on or off in the menu bar under **On-Screen Hints**.

- **Show next keys when I pause** is on by default. Turn it off to type
  sequences without the HUD or arrow navigation.
- **Appears after** controls how soon the list appears. The default
  is 220 ms. Choose **Immediately** to see it as soon as you start.
  Once the list is visible, each new group appears right away.
- The switches under **Keyboard** and **Shortcut List** control what
  appears while a layer is active. You can leave both off and still get
  next-key hints for sequences.

## If something feels off

**The list disappears before I can finish.** Open **Edit Tree…** and
click the timer button. **Pause between keys** starts at 500 ms and can
range from 300 ms to 2 seconds. The timer starts when you release Leader
and restarts after each matching key. Changing the hint delay leaves
that typing time unchanged.

**A key did nothing.** An unmatched key or a long pause cancels the
unfinished sequence. The keys you already pressed stay out of the
document. Release any held key, then start again with Leader.

**Hints are missing in one app.** Check **Choose Apps…** in General.
KeyPath hides hints in excluded apps, System Settings and macOS authentication dialogs.
Try a text document in another app.

**A row says From config.** KeyPath found a handwritten path without
a display name. You can follow it here. To change it, edit your
configuration file.

## Related guides

- [Choose Your Leader Key]({{ '/guides/leader-key/' | relative_url }})
- [Build a Leader Shortcut Tree]({{ '/guides/sequences/' | relative_url }})
