---
layout: default
title: General settings
---

# Make KeyPath look and behave the way you prefer

Open KeyPath → Settings → General.

- **Startup:** enable **Launch at login** to make your mappings available after you sign in. If macOS asks for approval, use **Open Login Items**. Turning it off does not stop your current session.
- Under **On-Screen Hints**, choose what you want to see **When a layer is active**. **Keyboard** shows the full layout, **Shortcut List** shows a compact reference, and **Both** shows the two together. **Off** is the default. With any of the three automatic options, KeyPath waits for a layer instead of opening the keyboard at launch. A keyboard you open yourself with ⌥⌘K stays open when you leave the layer.
  - **Show next keys when I pause** is on by default for [sequences]({{ '/guides/sequences/' | relative_url }}). Type the whole path, pause to see the next choices, or use the arrow keys to browse. This works even with automatic layer hints off. [See how to browse the list]({{ '/guides/shortcut-hud/' | relative_url }}).
  - **Show hints after** sets the delay for both kinds of hints. Start with 220 ms or choose **Immediately**. Shortcuts work as soon as you press them.
  - The menu bar’s **On-Screen Hints** submenu also has the layer and sequence choices. In Settings, **Layer change notification** controls the banner and sound.
- Under **Leader Key**, set **Keep Navigation active** to **While held** or **One key**. With **One key**, release the Leader and press a Navigation key. **Leader hold delay** sets how long it takes to activate Navigation. With active sequences on Space, Tab or Backtick, Navigation stays active while held. Releasing Leader on its own starts a sequence. A quick tap still types normally.
- **Keyboard Appearance:** compare key-label previews, choose whether unmapped keys stay normal or dim, set how see-through the overlay is (**Overlay opacity**), and choose whether it fades after a while without typing (**Fade when idle**).
  - **Global shortcuts** lets you toggle the overlay (⌥⌘K), reset and center it (⌥⌘L), and toggle the inspector (⌥⌘D) while other apps are active. Turn it off to use those shortcuts only in KeyPath. Remapping continues when you close the last window.
  - **Choose Apps…** lets you hide the keyboard and shortcut hints and mute KeyPath sounds in selected apps. Your remaps still work there. KeyPath always hides the keyboard and shortcut hints in System Settings and macOS authentication prompts.
  - Turn on **Hide detailed key legends** to use the simpler keycap layout. You can still hover over a key on the overlay to see its actions.
- **Recording:** choose sequences or combinations, and whether recording captures physical keys or includes your mappings.
- **Caps Lock rules** apply to all compatible keyboards by default. You can exclude keyboards or choose just one. See [Caps Lock and F18]({{ '/guides/driverless-caps-lock/' | relative_url }}) for details.
- **Advanced:** choose **Details…** beside Logs & Diagnostics or **Inspect…** beside Virtual Keys. Choose **Done** to return. Development builds also expose Experimental settings.

To import Karabiner-Elements rules, go to **Settings → Rules → Import**.

Appearance previews change only how keys are displayed. Recording choices apply to new recordings.

The keyboard overlay temporarily hides while you use System Settings or a macOS authentication dialog, then returns when you leave.

With more than one display, the overlay remembers where you put it on each one and opens on the display you're using. On a display it hasn't been on yet, it takes the same corner it had on the last one. ⌥⌘L centers it on the display you're using.
