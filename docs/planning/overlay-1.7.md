# Overlay drawing and side panel in 1.7

December 24, 2026 · Planned for 1.7, after the 1.6 release

KeyPath stays a SwiftUI app. Two parts of the overlay are worth a closer look: how the keyboard draws while typing, and how its side panel opens. Do the measurement first. It decides whether the keyboard needs any work at all.

## 1. Measure the overlay during fast typing

Each key is its own SwiftUI view with shadows and glows, and `OverlayKeyboardView` takes the pressed keys for the whole keyboard. A key press may therefore redraw much more than one key. That is a guess from reading the code. Nobody has measured it.

Record with Instruments (SwiftUI, Animation Hitches and Time Profiler), using a signed release build and a repeatable typing sequence:

- on the Mini, and on the Air both on battery and plugged in
- with the side panel closed and open
- with plain typing, Home Row Mods held, and a layer switch
- with nothing else building on that Mac

Report hitches, main-thread time per key press, the time from key press to highlight, and idle CPU. Set the pass mark before the first run. A starting point is no visible hitches, and main-thread work that fits in one frame per key press.

**Then decide**

| Result | Action |
| --- | --- |
| Passes on both Macs | Leave the keyboard in SwiftUI. Record the numbers here. |
| Fails, and a few views cause it | Fix those views, then measure again. |
| Still fails | Try the existing Metal keyboard drawing (`UI/KeyboardStage/Metal`) for the overlay. Compare it with the same test, and keep every key reachable by VoiceOver and UI automation. |

Remapping runs in a separate process, so slow drawing should affect how the overlay looks, not how keys behave. Confirm that during the measurement.

## 2. Let AppKit run the side panel

The window and its contents are animated separately and have to stay in step. `LiveKeyboardOverlayController+Inspector` resizes the window while a 60 Hz timer reveals the panel, and several flags track whether it is open, opening or closing. Two bugs came from this area:

- The window grew by a panel width each time **Customize…** was clicked, because opening did not check whether the panel was already open ([#1840](https://github.com/malpern-labs/KeyPath/pull/1840)).
- A SwiftUI popover in the panel [crashed the app](../bugs/2026-05-07-popover-crash-output-type-dropdown.md) while it animated its own size.

Give one AppKit owner the window size, the reveal and the panel state, with a single open, opening, closing or closed value in place of the flags. Check whether any popovers remain in the overlay window, and use native menus or popovers for them. Keep the panel's contents in SwiftUI.

**Acceptance**

- Opening twice, reopening while closing, and closing while opening all end at the right size. Tests cover each one.
- The keyboard does not move or change size when the panel opens or closes, including at a screen edge and on a second display.
- Reduce Motion skips the animation.
- The drawer key still works with a real click. Run the [drawer pointer check](../bugs/drawer-pointer-gesture-conflict.md).

## Not planned

- **Settings, rule editors, Tune Typing, the shortcut list and help** stay in SwiftUI. Nothing found so far justifies the risk to accessibility, translations and appearance.
- **The Settings window** keeps `ResizableWindow`, which puts back the resize option SwiftUI removes. Move the window to AppKit only if that causes more trouble.
