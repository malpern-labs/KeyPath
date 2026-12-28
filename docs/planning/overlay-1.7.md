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

**Result on the Mini, December 26, 2026: typing failed, was fixed, and now passes. The keyboard stays in SwiftUI.**

Pass mark, set before the first run: no visible stutter, and under 16.7 ms of main-thread work at a time (one frame at 60 Hz). A slow frame is one over that. Optimized build, M4 Pro, 60 Hz screen, keys sent by the USB test keyboard. Background jobs such as Spotlight were running, so treat small differences as noise.

| Test | Main-thread work per key | Slow frames | Longest |
| --- | --- | --- | --- |
| 144 keys at 120 words a minute, before | 55 ms | 155 | 78 ms |
| The same, after | 22 and 31 ms (two runs) | 2 and 11 | 45 and 53 ms |
| 240 keys at 200 words a minute, after | 17 and 20 ms (two runs) | 16 and 3 | 56 ms |
| 144 keys with the side panel open, after | 43 ms | 5 | 33 ms |
| 16 capitals with a key held as Shift, after | 68 ms a key press | 24, mostly 17 to 30 ms | 58 ms |
| 16 layer switches and back, after | 149 ms a key press | 81 | 59 ms |

Work per key is spread over the frames of the key's fade, so it can pass 16.7 ms without a slow frame. Idle with the overlay showing: 0.9% of one core.

- **Cause:** the overlay's root view read which keys were down, so each press and each release redrew all of the keys. Each key now watches only its own state (`LiveKeyStates`), and a key whose inputs did not change is not redrawn (`OverlayKeycapView: Equatable`).
- **Layer switches** were also drawn twice, once for the preview ("nav") and once for the confirmed layer ("Nav"). They are now drawn once. A switch still takes about 45 ms, over the mark, because every label changes. Nothing moves at that moment, so it is left alone.
- **Remapping** was not affected by slow drawing: the text was right in every run before the fix too. One run lost remapping for about two seconds because a password field was active, which is by design.
- **Not measured:** the Air, the time from key press to highlight, and hitches as Instruments counts them (its table came back empty when attached to a running app).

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

## 3. One look for keys a layer does not use

Decided by Micah, December 27, 2026, after comparing real captures: **Faded**. While a layer is on, keys it does not use are drawn at 30% strength in dark appearance and 75% in light appearance, legends included. It replaces the Normal / Dimmed setting, in Settings and on the command line, and an earlier choice is ignored.

The overlay keeps its SwiftUI drawing, with softly glowing legends and no light around the keys. The backlit Metal look was compared and set aside.

- [x] Compared the navigation overlay in both appearances. At 75% in light, unused keys keep a dark background behind their labels. The original dark reference still passes at 30%.

Decided December 28: keep the small hold mark visible while the key is held. When A doubles as Shift, the A and corner ⇧ stay together.

Still to decide: how keys that open a layer are labelled and which themes to keep.

## Not planned

- **Settings, rule editors, Tune Typing, the shortcut list and help** stay in SwiftUI. Nothing found so far justifies the risk to accessibility, translations and appearance.
- **The Settings window** keeps `ResizableWindow`, which puts back the resize option SwiftUI removes. Move the window to AppKit only if that causes more trouble.
