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
- **Advanced:** choose **Details…** beside Logs & Diagnostics or **Inspect…** beside Virtual Keys. Choose **Done** to return. In **Scripts & Links**, you can forget approvals even when the feature is off. Development builds also expose Experimental settings.

To investigate intermittent remapping problems, open **Advanced → Logs & Diagnostics → Details…** and turn on **Keep incident history for 30 days**. This is off by default on each Mac. KeyPath saves timestamps, event categories and counts in `~/Library/Logs/KeyPath/Incidents/history.json`. You can see when Secure Input paused remapping, when a queue limit stopped output and whether a restart succeeded. A blocked deletion burst does not tell you how much text an app deleted.

KeyPath keeps the newest records for up to 30 days, with a limit of 2,048 records and 256 KiB. A `historyTruncated` entry marks the point where older records were dropped. History excludes key names and typed text. KeyPath prunes old entries on launch, on each update and hourly while running. Turning the switch off clears incident history. The separate debug log keeps its usual rotation.

Open **Settings → Rules** to configure **Caps Word** or choose **Keyboard Options** in [Caps Lock Remap]({{ '/guides/driverless-caps-lock/' | relative_url }}).

To import Karabiner-Elements rules, go to **Settings → Rules → Import**.

Rules that need a held modifier are skipped, with one exception: a rule for left Command plus a letter or number that produces another letter or number, and lists Shift as optional. KeyPath imports it and hides Command for that key press. With Control, Option or right Command also held, your original shortcut still runs. The rule is skipped if the same file also remaps that key, or remaps or produces Command, Control or Option. The import summary lists every rule it skipped and why.

A Karabiner rule that lists no optional modifiers applies only while no modifier is held. KeyPath imports it, but applies it while modifiers are held too: a rule that turns H into Left Arrow also turns Command-H into Command-Left Arrow. The import summary names each rule this affects.

A Karabiner key that turns rules on while you hold it becomes a KeyPath layer. The key appears with your other imported rules, and the rules it turns on appear as "Karabiner layer" followed by the name the file used. The layer turns on as soon as you press another key while holding it. Layers started by two keys together, layers inside other layers, and layer rules limited to one app are skipped.

A Karabiner rule limited to an app is imported when the file names one app by its bundle ID, such as `com.apple.finder`. It then applies in that app only. In Karabiner the same text also matches apps whose bundle ID contains it, such as a beta version, and the import summary says so. Patterns with wildcards or alternatives are skipped.

Appearance previews change only how keys are displayed. Recording choices apply to new recordings.

The keyboard overlay temporarily hides while you use System Settings or a macOS authentication dialog, then returns when you leave.

With more than one display, the overlay remembers where you put it on each one and opens on the display you're using. On a display it hasn't been on yet, it takes the same corner it had on the last one. ⌥⌘L centers it on the display you're using.
