---
layout: default
title: "Choose Your Leader Key"
description: "Choose one key to start shortcuts, learn when to tap or hold it, and see the next keys when you pause."
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/leader-key/
---

# Choose Your Leader Key

A **Leader** is one key you choose to start shortcuts. For example, you
can use **Leader → E → C** for Copy and **Leader → E → V** for Paste.
You only have to remember **E** for Editing. Pause there and KeyPath
shows you the choices.

## Choose a key

Open **Settings → Rules → Leader Key**. Turn it on and choose a key.
KeyPath starts with **Space** selected. You can change it later without
rebuilding any shortcuts.

| If you want to… | Choose | To start a shortcut |
| --- | --- | --- |
| Keep a thumb on Space | **Space** | Hold it until Navigation activates, then release it on its own. A quick tap types a space. |
| Leave Space alone | **Tab** or **Backtick** | Hold and release it on its own. A quick tap still types Tab or a backtick. |
| Start with a single tap | **Right Control**, **Right Option** or **Caps Lock** | Tap and release it. This takes over that key’s usual function. |

If you use **Caps Lock Remap** for Escape or Hyper, choose another
Leader. The two rules need the same physical key.

## Try Copy, Paste and Undo

1. In **Settings → Rules**, find **Sequences** and click **Edit Tree…**
   to open **Leader Shortcuts**.
2. In an empty tree, choose **Editing**. Expand **E** and select **C**.
   The preview on the right highlights **Copy**. If you already have a tree,
   [add a group or shortcut]({{ '/guides/sequences/' | relative_url }}) instead.
3. Click **Try It**. Type **E** and then **C** without pressing Leader.
   Practice starts just after Leader and leaves your clipboard alone.
   Press **Esc** to finish.
4. Click **Save** and make sure **Sequences** is on. In a document,
   select some text, start with your Leader and type **E**, then **C**.

![Screenshot of the Leader Shortcuts tree with Editing expanded, Copy selected and the matching preview on the right]({{ '/images/help/leader-tree-editing.png' | relative_url }})

The example also has Navigation and Window Management linked below
Editing. You can use the Editing shortcuts on their own.

## Type from memory or pause for help

**Leader starts the path.** There’s no separate sequence key to press.
With Space, hold it, release it, then type **E → C**. With Right Control,
tap it and type **E → C**. Press the letters one at a time.

Pause after **E** to see the shortcut list, also called the HUD.
Press **C** to copy, **V** to paste or **Z** to undo. You can also use
**↑** and **↓** to select a row, **Return** to choose it or **Esc** to cancel.

<img src="{{ '/images/help/leader-hud-editing.png' | relative_url }}" width="237" alt="Screenshot of the shortcut HUD after E, with Copy selected above Paste and Undo">

When you know the path, type straight through. The action runs immediately.
A fast shortcut can finish before the list appears.

## Use a layer while holding Leader

With [Vim Navigation]({{ '/guides/vim-navigation/' | relative_url }}) enabled,
hold Leader **while pressing H** to move left. Release Leader to resume typing.

To take your finger off Leader first, open **Settings → Rules → Leader Key**
and choose **For one key**. Navigation then stays on for the next key you press.
**While I hold it** is the default. If a sequence starts when you release Leader,
the page says so, and Navigation works only while you hold the key.

With Space, Tab or Backtick, using a shortcut during the hold also prevents
a new sequence from starting when you let go.

For a one-handed alternative, [link Navigation to N]({{ '/guides/sequences/' | relative_url }}).
Then start a path and type **N → H**. You can change what **N → H** does
without changing what happens when you hold Leader and press **H**.

**Hyper** combines Control, Option, Command and Shift. You hold it like a
modifier. [Quick Launcher]({{ '/guides/quick-launcher/' | relative_url }})
has its own grid and activation settings.

## Fine-tune the timing

- If holding Space takes too long, change **Settings → Rules → Leader Key → Leader hold delay**.
- If the list appears too soon or too late, change **On Screen → Appears after**.
- If you need more time to type the next letter, use the timer button in
  **Edit Tree…** to change **Pause between keys**.

## Related guides

- [Build a Leader Shortcut Tree]({{ '/guides/sequences/' | relative_url }})
- [Browse Leader Shortcuts with Hints]({{ '/guides/shortcut-hud/' | relative_url }})
- [One Key, Multiple Actions]({{ '/guides/tap-hold/' | relative_url }})
- [Keyboard Concepts]({{ '/guides/concepts/' | relative_url }})
