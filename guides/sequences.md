---
layout: default
title: "Type Memorable Shortcut Paths"
description: "Build groups of shortcuts, preview the next keys and practice without running actions"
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
3. Open **Sequences → Edit Tree…** and choose **Navigation** in the empty
   tree. If you already have shortcuts, use **+ → Link Layer → Navigation**
   and press **N**.
4. Expand **N** and select **H**. The preview highlights the same choice
   you’ll see when you pause while typing.
5. Click **Try It** and type **N → H**. Practice starts after Leader and
   runs no actions. Press **Esc** to finish. Click **Save** and make
   sure **Sequences** is on.

```
Leader                       Tap Right Control
  ▾ [ N ]  Navigation
      ├─ [ H ]  Left
      ├─ [ J ]  Down
      ├─ [ K ]  Up
      └─ [ L ]  Right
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

## Build your own shortcut tree

In **Settings → Rules**, click **Edit Tree…** beside **Sequences**.
You can also open **Sequences** from the command palette. Both open
the same editor, even when your Leader key is off.

Try making **Leader → E → C** copy the selection. Select **Leader**,
click **New Group** (⇧⌘N), press **E** and name the group **Editing**.
With Editing selected, click **Add Shortcut** (⌘N), press **C**, search
for **Copy** and press **Return**. Add **V** for Paste the same way.
On an empty tree, the **Editing** starter gives you Copy, Paste and Undo
in one click.

- Click a keycap and press a different key to rebind a shortcut or a
  whole group. KeyPath tells you which shortcut already uses a taken key.
- Press **⌘F** and type an action name or path such as **ec**.
  Use the arrows to select a match and **Return** to reveal it in the tree.
- With a shortcut selected, press **⌘K** to change the action. You can
  also choose **Open Application…** to launch an app.
- Drag a group or shortcut onto another group or **Leader** to move it.
  You can also use **… → Move To**. All the keys below a group move with it.
- **⌘Z** undoes a change. **⇧⌘Z** redoes it. **⌘S** saves the tree.

Use up to five keys after Leader. Paths can share their first keys.
**E → C** and **E → V** can coexist. **E** on its own would make both
longer paths unreachable, so a group needs at least one shortcut inside.

## Reuse shortcuts from a layer

Choose **+ → Link Layer** to use an enabled layer for the next key press.
You can link a layer inside a group from the group’s **…** menu.
For example, **N** opens Navigation for one press. If you change your
mind, wait five seconds and the layer clears.

Changing **N → H** here affects only this path. Holding Leader and
pressing **H** still uses the original mapping. Use **Open Shared Rule**
to see where the mapping comes from. To undo all changes to a link,
select it and choose **Restore Linked Shortcuts**. Quick Launcher
keeps its own editor and grid.

To turn off a layer you use in a sequence, first change or delete that
sequence. KeyPath checks that every destination still has mappings.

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
keys, then **H** to move left. Handwritten choices without a name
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
restarts after each matching key. Click the timer in the editor to
adjust **Pause between keys** from 300 ms to 2 seconds.
An unmatched key or a pause beyond the limit cancels the incomplete
sequence. The app won’t receive those keys, even if you hold one past
the timeout. Release the key to type it normally again, or tap Leader
to start a new sequence.

## Keep handwritten shortcuts

While the editor has at least one active path, Leader recognizes your
handwritten paths too. Keep their definitions and virtual keys together
at the end of the file. KeyPath leaves them there when you edit or delete
a sequence in the visual editor. If a path conflicts or KeyPath can’t
preserve the file safely, the save stops and the existing file stays intact.
Handwritten entries show a lock. Edit those in your configuration file.
You can add shortcuts beside them in the tree.

## Related guides

- [Choose Your Leader Key]({{ '/guides/leader-key/' | relative_url }})
- [Press Two Keys at Once]({{ '/guides/chords/' | relative_url }})
- [What You Can Build]({{ '/guides/use-cases/' | relative_url }})
