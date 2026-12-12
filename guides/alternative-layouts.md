---
layout: default
title: "Alternative Layouts"
description: "Follow your Mac’s input source or remap keys to an alternative layout in KeyPath"
theme: parchment
header_image: header-alternative-layouts.jpg
permalink: /guides/alternative-layouts/
---


# Alternative Layouts

If the letters you type differ from the overlay, open the overlay settings and choose **Keymap → System**. KeyPath will show labels from the current macOS input source and update them when you switch sources.

Apply your layout in one place, either macOS or KeyPath.

- **System** follows your Mac’s input source. Use it if macOS already handles your layout.
- **QWERTY** keeps U.S. labels even when the Mac’s input source changes. Both System and QWERTY remove KeyPath’s layout remaps and leave your other rules in place.
- **Other keymaps** change the labels and remap keys from U.S. QWERTY positions. Select **U.S.** in macOS first. Applying the same layout in both places can produce unexpected characters.

---

## Why consider switching?

The case for an alternative layout comes down to ergonomics:

```
  QWERTY home row:          Colemak home row:
  ┌───┬───┬───┬───┬───┐    ┌───┬───┬───┬───┬───┐
  │ A │ S │ D │ F │ G │    │ A │ R │ S │ T │ D │
  └───┴───┴───┴───┴───┘    └───┴───┴───┴───┴───┘
    ↑                         ↑
    32% of English on         74% of English on
    the home row              the home row
```

On QWERTY, your fingers leave the home row for most letters. On an ergonomic layout like Colemak or Dvorak, the most frequent letters are right under your fingertips. Less reaching means less strain, especially over long typing sessions.

That said, switching layouts is a commitment — expect weeks of slower typing before you regain speed. Many people find it worthwhile; others prefer to stay on QWERTY and use [Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }}) or a [Hyper key]({{ '/guides/use-cases/' | relative_url }}) instead.

---

## Supported layouts

### Colemak

The most popular QWERTY alternative. Moves 17 keys but keeps many common shortcuts (Z, X, C, V) in their QWERTY positions.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ Q │ W │ F │ P │ G │ J │ L │ U │ Y │ ; │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ A │ R │ S │ T │ D │ H │ N │ E │ I │ O │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Z │ X │ C │ V │ B │ K │ M │ , │ . │ / │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** People who want better ergonomics but don't want to relearn every shortcut. Cut/Copy/Paste stay in the same spot.

[Learn more about Colemak](https://colemak.com/)

---

### Colemak-DH

A modern refinement of Colemak that moves D and H off the center column to reduce lateral finger stretches — especially useful on columnar and split keyboards.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ Q │ W │ F │ P │ B │ J │ L │ U │ Y │ ; │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ A │ R │ S │ T │ G │ M │ N │ E │ I │ O │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Z │ X │ C │ D │ V │ K │ H │ , │ . │ / │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** Split and columnar keyboard users. If you own a Corne, Sofle, or Kinesis, this is a strong choice.

[Learn more about Colemak-DH](https://colemakmods.github.io/mod-dh/)

---

### Dvorak

The classic alternative layout, designed in the 1930s. Emphasizes hand alternation and puts all vowels on the left home row.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ ' │ , │ . │ P │ Y │ F │ G │ C │ R │ L │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ A │ O │ E │ U │ I │ D │ H │ T │ N │ S │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ ; │ Q │ J │ K │ X │ B │ M │ W │ V │ Z │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** People who want maximum home row usage and don't mind relearning all shortcuts. Dvorak is built into every operating system.

[Learn more about Dvorak](https://en.wikipedia.org/wiki/Dvorak_keyboard_layout)

---

### Workman

Designed to reduce lateral finger movement and prioritize comfortable key positions based on actual finger mechanics, not just distance.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ Q │ D │ R │ W │ B │ J │ F │ U │ P │ ; │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ A │ S │ H │ T │ G │ Y │ N │ E │ O │ I │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Z │ X │ M │ C │ V │ K │ L │ , │ . │ / │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** People who find Colemak's same-hand sequences uncomfortable and want a layout that feels natural for extended typing.

[Learn more about Workman](https://workmanlayout.org/)

---

### Graphite

A newer layout optimized for low finger travel with 65% home row usage and balanced hand distribution.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ B │ L │ D │ W │ Z │ Y │ O │ U │ J │ ; │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ N │ R │ T │ S │ G │ P │ H │ A │ E │ I │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Q │ X │ M │ C │ V │ K │ F │ , │ . │ / │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** People who want cutting-edge optimization and are comfortable with a layout that doesn't prioritize QWERTY shortcut compatibility.

[Learn more about Graphite](https://github.com/joa/graphite)

---

### AZERTY

The standard French keyboard layout, used in France and Belgium. Swaps A/Q and Z/W from QWERTY and moves M to the home row.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ A │ Z │ E │ R │ T │ Y │ U │ I │ O │ P │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Q │ S │ D │ F │ G │ H │ J │ K │ L │ M │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ W │ X │ C │ V │ B │ N │ , │ ; │ : │ ! │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** French-speaking users who need the standard national layout displayed in KeyPath's overlay.

[Learn more about AZERTY](https://en.wikipedia.org/wiki/AZERTY)

---

### QWERTZ

The standard German keyboard layout, also used across Central Europe. The main difference from QWERTY is swapped Y and Z keys.

```
  ┌───┬───┬───┬───┬───┬───┬───┬───┬───┬───┐
  │ Q │ W │ E │ R │ T │ Z │ U │ I │ O │ P │
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ A │ S │ D │ F │ G │ H │ J │ K │ L │ ö │  ← home row
  ├───┼───┼───┼───┼───┼───┼───┼───┼───┼───┤
  │ Y │ X │ C │ V │ B │ N │ M │ , │ . │ - │
  └───┴───┴───┴───┴───┴───┴───┴───┴───┴───┘
```

**Best for:** German-speaking users who want the correct national layout in KeyPath's overlay.

[Learn more about QWERTZ](https://en.wikipedia.org/wiki/QWERTZ)

---

## Match the overlay to what you type

1. Open the keyboard overlay and click the gear to open the settings shelf.
2. Choose **Physical Layout** to match the shape of your keyboard.
3. Choose **Keymap → System**. The System card shows your current input source.
4. To add an input source, click **Open Keyboard Settings** and find **Input Sources**. Switch sources using the Mac’s input menu.
5. Try an unmapped letter and a shifted symbol in a blank TextEdit document. Check shortcuts in the apps you use. An input method that combines several keystrokes can produce text beyond what a single key label shows.

![The System card above fixed keymaps, with QWERTY selected]({{ '/images/help/alt-layouts-keymap-picker.png' | relative_url }})

For example, select **U.S.** in macOS and **Colemak** in KeyPath. With remapping active, pressing the physical E key types **f** unless another rule overrides it. If you prefer to use the macOS Colemak input source, choose **System** in KeyPath first. For a full international layout, including shifted symbols, use the corresponding macOS input source with **System**.

**Tip:** If you're learning a new layout, keep the KeyPath overlay visible on your desktop as a cheat sheet. As you build muscle memory, you'll glance at it less.

---

## Tips for learning a new layout

1. **Start with 15 minutes a day.** Don't switch cold turkey — practice on a typing tutor alongside your regular layout.
2. **Use KeyPath's overlay** as a visual reference. It shows the layout on your actual keyboard.
3. **Expect 2-4 weeks** of slower typing before you start to feel comfortable. Most people reach their QWERTY speed in 1-3 months.
4. **Keep shortcuts familiar.** Layouts like Colemak preserve Z/X/C/V positions, so Cut/Copy/Paste still work. On Dvorak, consider remapping shortcuts separately.
5. **Combine with Home Row Mods.** [Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }}) can be configured for your home row positions. Verify modifier shortcuts with your macOS input source and apps; not every layout or IME combination has physical compatibility evidence.

---

## Related guides

- **[Keyboard Concepts]({{ '/guides/concepts/' | relative_url }})** — Layers, modifiers, and tap-hold fundamentals
- **[Keyboard Layouts]({{ '/guides/keyboard-layouts/' | relative_url }})** — Physical keyboard support (ANSI, split, ergonomic)
- **[Shortcuts Without Reaching]({{ '/guides/home-row-mods/' | relative_url }})** — Set up modifiers by key position
- **[What You Can Build]({{ '/guides/use-cases/' | relative_url }})** — All KeyPath features at a glance
- **[One Key, Multiple Actions]({{ '/guides/tap-hold/' | relative_url }})** — Fine-tune dual-role key behavior
- **[Back to Docs](https://malpern.github.io/KeyPath/docs)**

## External resources

- **[Colemak](https://colemak.com/)** — Official Colemak site with learning resources
- **[Colemak-DH](https://colemakmods.github.io/mod-dh/)** — The DH modification explained
- **[Workman Layout](https://workmanlayout.org/)** — Workman's design philosophy
- **[Graphite](https://github.com/joa/graphite)** — Graphite layout source and analysis
- **[KeyBr](https://www.keybr.com/)** — Free typing tutor that supports alternative layouts
- **[MonkeyType](https://monkeytype.com/)** — Typing practice and speed testing
- **[Ben Vallack's layout journey](https://www.youtube.com/watch?v=3zgJLUHQYjY&list=PLCZYyvXAdQpsVKWXVE-7u2w07XXp9NoWI)** — One person's transition through multiple layouts
