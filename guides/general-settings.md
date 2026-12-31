---
layout: default
title: General settings
---

# Make KeyPath look and behave the way you prefer

Open KeyPath → Settings → General.

- **Startup:** enable **Launch at login** to make your mappings available after you sign in. If macOS asks for approval, use **Open Login Items**. Turning it off does not stop your current session.
- **Leader Key** options have moved to [Settings → Rules → Leader Key]({{ '/guides/leader-key/' | relative_url }}), next to the key itself.
- **Updates:** choose how KeyPath checks for and installs new versions.
- **Simulator, Scripts & Links, Virtual Keys, and Logs & Diagnostics** have moved to **Settings → Advanced**.

## Choose what appears on screen

Open KeyPath → Settings → **On Screen**. The two pictures show your own Navigation layer, or sample arrow keys until KeyPath has read it. Use the switch under each one to choose what appears when you hold a layer key. Click a picture to see its options.

- **Keyboard** shows the full layout. Choose symbols or words for **Key labels**. Keys the active layer doesn’t use fade automatically. **Keys with several actions** can show **All labels** or **Fewer**; you can still hover over a key on the overlay to see its actions. On the base layer, if a key shows a small hold symbol in the corner, it stays visible while you hold the key. **Overlay opacity** and **Fade when idle** help you see your work behind it. **Customize…** opens the overlay’s own panel for layout, keycaps and colors.
  - Open **Customize… → Keycap Style** to choose Default or one of the first 20 designs in the [Keyboard Photo Atlas](https://malpern.github.io/keyboard-photo-atlas/). **Browse all 100 keysets** opens the full directory in your browser. Older selections still load.
  - The colors and markings follow the edition shown in the atlas. KeyPath uses Mac controls, system fonts and similar symbols for illustrated keys. Small Japanese characters are decorative. Changing the style leaves your typing layout and rules alone. Layer actions and held keys take priority.
  - From the command line, try `keypath-cli settings set keycap-colors=mizu`. Use `keypath-cli settings get keycap-colors` to see the current choice and accepted names, including older designs.
- **Shortcut List** shows a compact reference. **Show next keys when I pause** is on by default for [sequences]({{ '/guides/sequences/' | relative_url }}). It works even with the list switched off for layers. [See how to browse the list]({{ '/guides/shortcut-hud/' | relative_url }}).
- **Appears after** sets the delay for both kinds of hints. Start with 220 ms or choose **Immediately**. Shortcuts work as soon as you press them.
- **Always explain password fields** keeps showing a short note that your original keys work there. Otherwise KeyPath shows it the first three times, or every time if you use KeyPath for an alternative layout.
- **More…** has the settings you change once:
  - **Global shortcuts** lets you toggle the overlay (⌥⌘K), reset and center it (⌥⌘L), and toggle the inspector (⌥⌘D) while other apps are active. Turn it off to use those shortcuts only in KeyPath. Remapping continues when you close the last window.
  - **Layer change notification** controls the banner and sound.
  - **Hide in specific apps** hides the keyboard and shortcut hints and mutes KeyPath sounds in the apps you add. Your remaps still work there. KeyPath always hides the keyboard and shortcut hints in System Settings and macOS authentication prompts.

Both pictures are off by default. When either is on, KeyPath waits for a layer instead of opening the keyboard at launch. A keyboard you open yourself with ⌥⌘K stays open when you leave the layer. The menu bar’s **On-Screen Hints** submenu has the same layer and sequence choices.

## Test, troubleshoot or remove KeyPath

Open KeyPath → Settings → **Advanced**. Each row opens its own window or sheet. Choose **Done** to return from a sheet.

- **Simulator** tests keys without typing into your other apps.
- **Scripts & Links** sets [what shortcuts may run]({{ '/guides/script-execution/' | relative_url }}). You can forget approvals even when the feature is off.
- **Virtual Keys** lists keys that other apps can trigger.
- **Logs & Diagnostics** helps track down a problem.
- **Backups** takes you [back to earlier rules]({{ '/guides/restore-rules/' | relative_url }}).
- **Uninstall KeyPath** backs up your rules first. [See what it removes]({{ '/guides/uninstall/' | relative_url }}).

To investigate intermittent remapping problems, open **Advanced → Logs & Diagnostics → Details…** and turn on **Keep incident history for 30 days**. This is off by default on each Mac. KeyPath saves timestamps, event categories and counts in `~/Library/Logs/KeyPath/Incidents/history.json`. You can see when Secure Input paused remapping and which app macOS said was using it, when a queue limit stopped output and whether a restart succeeded. A blocked deletion burst does not tell you how much text an app deleted.

KeyPath keeps the newest records for up to 30 days, with a limit of 2,048 records and 256 KiB. A `historyTruncated` entry marks the point where older records were dropped. For the app, KeyPath saves only its bundle identifier, such as `com.apple.Safari`. KeyPath checks just after remapping stops, so a very short use can be missed or credited to the next app. If an app in the background is using Secure Input, macOS can name the app in front instead, so treat the name as a clue. If the same app keeps appearing, also check what else is running. `com.apple.loginwindow` usually means the screen was locked, and `com.apple.SecurityAgent` a macOS password prompt. History excludes key names and typed text. KeyPath prunes old entries on launch, on each update and hourly while running. Turning the switch off clears incident history. The separate debug log keeps its usual rotation.

## Import and other rules

Open **Settings → Rules** to configure **Caps Word** or choose **Keyboard Options** in [Caps Lock Remap]({{ '/guides/driverless-caps-lock/' | relative_url }}).

To import Karabiner-Elements rules, go to **Settings → Rules → Import**.

Rules that need a held modifier are skipped, with one exception: a rule for left Command plus a letter or number that produces another letter or number, and lists Shift as optional. KeyPath imports it and hides Command for that key press. With Control, Option or right Command also held, your original shortcut still runs. The rule is skipped if the same file also remaps that key, or remaps or produces Command, Control or Option. The import summary lists every rule it skipped and why.

A Karabiner rule that lists no optional modifiers applies only while no modifier is held. KeyPath imports it, but applies it while modifiers are held too: a rule that turns H into Left Arrow also turns Command-H into Command-Left Arrow. The import summary names each rule this affects.

A Karabiner key that turns rules on while you hold it becomes a KeyPath layer. The key appears with your other imported rules, and the rules it turns on appear as "Karabiner layer" followed by the name the file used. The layer turns on as soon as you press another key while holding it. Layers started by two keys together, layers inside other layers, and layer rules limited to one app are skipped.

A Karabiner rule limited to an app is imported when the file names one app by its bundle ID, such as `com.apple.finder`. It then applies in that app only. In Karabiner the same text also matches apps whose bundle ID contains it, such as a beta version, and the import summary says so. Patterns with wildcards or alternatives are skipped.

Appearance previews change only how keys are displayed.

The keyboard overlay temporarily hides while you use System Settings or a macOS authentication dialog, then returns when you leave.

With more than one display, the overlay remembers where you put it on each one and opens on the display you're using. On a display it hasn't been on yet, it takes the same corner it had on the last one. ⌥⌘L centers it on the display you're using.
