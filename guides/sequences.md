---
layout: default
title: "Build a Leader Shortcut Tree"
description: "Organize shortcuts into groups, try a path without running it, and reuse keys from a layer."
theme: parchment
header_image: header-leader-key.jpg
permalink: /guides/sequences/
---

# Build a Leader Shortcut Tree

Give related shortcuts the same first letter. With **E** for Editing,
you can follow it with **C** to copy, **V** to paste or **Z** to undo.
Each shortcut you add gets its own row in the group.

> Look for **Edit Tree…** beside **Sequences** in **Settings → Rules**.
> If you see **Customize…** there, your version uses the earlier editor.
> Open Help in that version for matching instructions.

The keyboard overlay stays out of the way while the editor is open, so you can always reach **Save**.

## Make your first group

1. Click **Edit Tree…** to open **Leader Shortcuts**. You can also
   choose **Sequences** from the command palette.
2. If the tree is empty, click **Editing** under **Start with a group**.
   This adds Copy, Paste and Undo. You can edit the tree even with Leader off.
3. Expand **E** and select **C**. Follow the path along the bottom of
   the window. The preview on the right shows what you’ll see after **E**.

![Screenshot of Leader Shortcuts with the path Leader, E, C selected, the Copy action and Try It button]({{ '/images/help/leader-tree-editing.png' | relative_url }})

The two rows with chain icons in this example are optional links to layers.
Your first tree only needs Editing.

**Already have a tree?** Select **Leader** at the top, choose **New Group**
(⇧⌘N), press an unused key and name the group. Select the group to add
shortcuts inside it. You can nest groups to make longer paths.

## Add Cut and try it safely

1. Select **Editing** and click **Add Shortcut** (⌘N).
2. Press **X**. Search for **Cut** and press **Return**.
3. Click **Try It** (⌘R). Type **E → X**. You’ll see Cut in the preview.
   Practice starts after Leader and runs no actions, so you can take
   your time. Try **E → C** next, or use the arrows and Return.
4. Press **Esc** or click **End Practice**, then **Save** (⌘S).

To use your shortcuts, enable both **Leader Key** and **Sequences** in
**Settings → Rules**. Start with your [chosen Leader]({{ '/guides/leader-key/' | relative_url }}),
then type the letters. With Space, hold and release it on its own.
With Right Control, tap and release it.

## See what comes next

Pause after **E** to see the Editing shortcuts. Here’s the original group
before you added Cut.

<img src="{{ '/images/help/leader-hud-editing.png' | relative_url }}" width="237" alt="Screenshot of the Editing HUD with C for Copy, V for Paste and Z for Undo">

Press the letter you want, or [browse with the arrow keys]({{ '/guides/shortcut-hud/' | relative_url }}).
You can type the whole path before the list appears.

## Change or move a shortcut

| To do this | In the editor |
| --- | --- |
| Find a shortcut | Press **⌘F**. Search for a name such as **Copy** or a path such as **ec**. Use the arrows and **Return** to reveal it. |
| Change a key | Click its keycap and press a new key. Changing a group’s key updates every path inside it. |
| Change the action | Select the shortcut and press **⌘K**. Search for an action or choose **Open Application…**. |
| Rename an item | Use the pencil or **… → Rename…** on an editable shortcut or group. |
| Move a branch | Drag it onto a group or **Leader**, or choose **… → Move To**. Its children move with it. |
| Undo or redo | Press **⌘Z** to undo or **⇧⌘Z** to redo. |

Each path can have up to five keys after Leader. Two shortcuts can
share a group, but a key at the same level can only do one thing.
For instance, **E** can open Editing or run an action. To keep **E → C**
and **E → V**, leave **E** as a group. Add a shortcut to an empty group
or remove the group before saving.

## Reuse a layer

Enable **Vim Navigation** in **Settings → Rules**. In **Edit Tree…**, choose
**+ → Link Layer → Navigation**, then press **N**. To put the link inside a
group instead, use that group’s **… → Link Layer** menu.

Expand **N** and select **H**. The chain icon marks a link to the shared
Navigation rule. **Open Shared Rule** takes you to its original mappings.

![Screenshot of Navigation linked to N with H selected for Left and Open Shared Rule below the preview]({{ '/images/help/leader-tree-navigation.png' | relative_url }})

Now **Leader → N → H** moves the cursor left once. The next **H** types
the letter. If you pause after **N**, the linked layer clears after
five seconds unless you start browsing with the arrows.

Changes under **N** apply only to this path. Holding Leader and pressing
**H** still uses the original mapping. Select the link and choose
**Restore Linked Shortcuts** to remove its local changes. If you
turn the linked layer off, its shortcuts wait until you turn it back on.
Your other shortcuts keep working.

[Quick Launcher]({{ '/guides/quick-launcher/' | relative_url }}) keeps its
own editor and grid. To put a single app in a group, use **Add Shortcut**
and choose **Open Application…**.

## Keep handwritten shortcuts

A lock marks shortcuts from your configuration file. Edit those paths
in the file. You can add shortcuts beside them in the tree. Keep
handwritten sequences and their virtual keys together at the end of
the file. Saving or removing a shortcut in the editor preserves that
section. If a path conflicts or KeyPath can’t safely preserve the file,
it stops the save and leaves the existing file intact.

Leader can start handwritten paths while **Sequences** is on and the tree
has at least one active shortcut. Removing the last managed path stops
Leader from starting sequences. It leaves the handwritten definitions in place.

## Related guides

- [Choose Your Leader Key]({{ '/guides/leader-key/' | relative_url }})
- [Browse Leader Shortcuts with Hints]({{ '/guides/shortcut-hud/' | relative_url }})
- [Press Two Keys at Once]({{ '/guides/chords/' | relative_url }})
