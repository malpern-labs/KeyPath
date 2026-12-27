# Overlay: performance and refactoring notes

Written 2026-12-26 after measuring the live overlay on the Mac mini (M4 Pro,
1080p, 60 Hz, optimized build). The aim: whichever way the keyboard is drawn,
SwiftUI or Metal, it stays fast, and we can tell when it stops being fast.

The pass mark is one frame, 16.7 ms at 60 Hz. The Air has not been measured.

## Where it stands

| What | Before #1886 | Now |
| --- | --- | --- |
| Typing 144 keys at 120 wpm | 55 ms a key, 155 slow frames | 22 to 31 ms, 2 to 11 slow frames |
| Typing 240 keys at 200 wpm | not measured | 17 to 20 ms a key |
| Typing with the side panel open | not measured | 43 ms a key |
| Held Shift | 32 slow frames | 24 |
| 16 layer switches | 118 slow frames | 81 (about 45 ms a switch) |
| Idle | not measured | 0.9% of one core |

Plain typing is acceptable. Layer switches and typing with the side panel open
are still over the mark.

## What is in place

- **One answer per key** (`OverlayKeyFace`, `OverlayKeyFaceSource`). The rules for
  a key's style, color, label and layer icon were in four places: the keycap,
  `BaseKeycap`, part of the keyboard view, and a test double that tested itself.
  They are now worked out once per key by the keyboard and handed to whichever
  renderer draws it.
- **A redraw count test** (`OverlayRedrawTests`, `OverlayRedrawProbe`). A press
  draws one key, a highlight draws one key, a layer change draws each key at most
  once. It counts instead of timing, so it is the same on every Mac and runs in CI.
  Removing the key comparison makes it fail.
- **A side by side prototype** (Help > Compare Overlay Keyboards, debug builds, or
  `defaults write com.keypath.KeyPath OVERLAY_COMPARISON_ENABLED -bool YES`).
  The SwiftUI keycaps and the Metal keyboard, both fed by `OverlayKeyFaceSource`
  and by real typing.

## Issues, ranked by what they cost

Each has the evidence and how to tell it is fixed.

### 1. The overlay's root view redraws for almost anything

`LiveKeyboardOverlayView` reads about 27 view-model properties and holds about 40
`@State` and `@AppStorage` values. Any one changing re-runs the root, the header,
the side panel host and the keyboard, and compares every key. This is why typing
with the side panel open costs 43 ms a key.

Do: split it into children that each read only what they draw (header, keyboard,
side panel), as was done for the keys. Pass the keyboard a single value that
changes only when its content does.
Measure: the redraw test extended to host the whole overlay; `panel` scenario
under 16.7 ms.

### 2. A layer switch does work that is already known

A switch reloads rule collections and custom rules from disk, runs the mapping
builder and simulator, logs heavily and sets several properties one after
another, each a separate redraw. `prebuiltLayerMappings` already holds the answer
for every layer.

Do: on a switch, read the prebuilt mapping and set one value. Reload rules only
when the rules change.
Measure: `layer` scenario; a signpost from "layer event received" to "frame
shown" under 16.7 ms.

### 3. Every key is an editor all the time

Each key carries hover tracking, two tap gestures, a drag gesture, a context
menu, a tooltip and accessibility, even when nobody is editing. That is the bulk
of the 64 inputs a keycap takes.

Do: a display-only keycap (the face, pressed state, scale), with the editing
behaviors added by a wrapper only while editing. This is also what a Metal
keyboard needs: it has no per-key SwiftUI view to hang them on.
Measure: keycap inputs under 15 when not editing; redraw test unchanged.

### 4. Dark mode draws each key's content three times

Two blurred copies plus the crisp one, plus a shadow, for the glow.

Do: one blurred layer for the whole keyboard, or glow only on pressed and
highlighted keys.
Measure: `plain` scenario in dark and light should match.

### 5. About 95 floating letters exist for one animation

`FloatingKeymapLabel` views are always present so letters can fly when the layout
changes (QWERTY to Colemak). `targetFrameFor` searches linearly for each.

Do: create them only for the length of the switch. Or drop the animation.
Measure: view count with the overlay idle; first-show time.

### 6. Editing commands are rebuilt on every root redraw

`OverlayAssignmentCommands` goes into the environment as fresh closures each
time, which defeats comparisons below it.

Do: build once per layer and keep.

### 7. A system job lives in a view

The keyboard view posts a synthetic Caps Lock event from `.onChange(of:
isCapsLockOn)`. Drawing code should not send key events; a second keyboard view
(the prototype, Settings) would send it twice.

Do: move it to the view model or a service.

### 8. Nothing reports timing

There are no signposts. The only way to know the overlay's speed is the
measuring scripts kept outside the repo.

Do: `OSSignposter` intervals for "key event to frame" and "layer event to
frame"; move the measuring scripts into `Scripts/` as one command that prints the
table above and fails over the mark. Run it on the Mini and the Air.

### 9. Smaller things

- Two rules decide when a letter is hidden: the keycap's and
  `shouldHideFloatingLabel`. They differ slightly. Use one.
- `standardKeyContent` still picks the keycap style itself; `face.route` has the
  same answer.
- Four overlay pictures in the picture tests are out of date.
- Key presses reach the keyboard's state by notification, but layer changes are
  pushed into one object by the overlay's controller, and capture is switched on
  and off by the overlay window. A second window showing the keyboard (the
  prototype, Settings) has to borrow that object. The state should belong to a
  service that windows subscribe to.

## What Metal changes, and what it does not

The Metal keyboard (`UI/KeyboardStage`) draws all keys in one pass, so the cost
of a frame does not depend on how many keys changed. Presses get travel, light
and a ripple that SwiftUI cannot do cheaply.

It does not fix issues 1, 2, 7 or 8, which are about what happens before
drawing. And it adds its own:

- **Its host redraws a SwiftUI layer every animation frame.**
  `KeyboardStageHost` runs a `TimelineView`, and `KeyboardStageSemanticOverlay`
  (a legend and a hit target per key) is rebuilt on each tick. For the overlay the
  animation should run inside the Metal view, with SwiftUI told only when the
  scene changes.
- **Legends are text only.** Symbols and app icons are drawn by SwiftUI on top
  in the prototype. A real version needs an icon atlas.
- **It waits for its window to be the key window** before drawing. The overlay
  never is. The prototype adds a switch (`keyboardStageDrawsWhenNotKey`).
- **Colors come from a fixed set of roles.** The prototype adds a per-key tint;
  colorways are not carried over.
- **Reduce Motion and no-Metal machines fall back to SwiftUI**, so both
  renderers stay.

Measured on the Mini (debug build, 144 keys at 120 wpm, the real overlay
hidden, one keyboard showing in the comparison window). Compare the rows with
each other, not with the table at the top:

| Keyboard | Main thread | Slow frames |
| --- | --- | --- |
| SwiftUI keycaps | 45 ms a key | 60 |
| Metal, as first hosted | 44 ms a key | 84 |
| Metal, after the two fixes below | 28 ms a key | 20 |

What the profile showed for Metal as first hosted: Metal's own drawing was 7%
of the main thread. The rest was SwiftUI work repeated on every animation
frame: a legend view and a click target for each key
(`KeyboardStageSemanticOverlay`), and the label sheet's descriptors being put in
a set, sorted and hashed again for every frame.

Fixed: a keyboard that is only watched leaves the per-key SwiftUI views out
(`keyboardStageIsInteractive`), and the label sheet answers a repeat request
without sorting. Still open: the host compares whole scenes several times a
frame (about 100 ms of the run), and the animation clock is still a SwiftUI
`TimelineView`.

Two things found on the way:

- **The first version of the prototype was not Metal at all.** The label sheet
  held 64 labels, a full keyboard needs about 75, so Metal gave up and the
  SwiftUI stand-in drew the keyboard with nothing on screen or in the log to say
  so. The sheet now holds 128, the failure is logged, and the comparison window
  says in red when the lower keyboard is not Metal.
- **A hidden overlay still redraws its keys** while anything keeps key capture
  on. The numbers above include that cost for every row.

Not in the prototype: website icons, hold labels while pressed, function-key
symbols, shift symbols, the scooped home row, editing, the layout-switch
animation.

## Requirements worth challenging

These exist today and cost more than they seem to give. They are product
decisions.

1. **The overlay is also the editor.** Display-only until editing starts (issue 3).
2. **Seven kinds of layer key** (arrow, app icon, website icon, window-manager
   symbol, fn key, pack subtitle, unmapped), each with exceptions. Three would
   do: a symbol, an icon, or a word.
3. **Two styles for unmapped layer keys** (dimmed, or like the base layer). One
   setting, two paths through everything. Pick one.
4. **The flying-letters animation** on layout change (issue 5).
5. **The dark-mode glow** (issue 4).
6. **The tap label rule for tap-hold keys.** Subtle enough that its test had
   drifted from the app.
7. **Keycap color themes.** Each multiplies what must look right, twice over
   with two renderers.

Keep: per-key app icons, pack colors, held-key and one-shot highlighting.

## Suggested order

1. Signposts and the one-command measurement (8), so the rest can be judged.
2. Layer switch from the prebuilt mapping (2).
3. Split the root view (1).
4. Display-only keycap (3), then the glow (4) and floating letters (5).
5. Decide on Metal after trying the prototype. If yes: animation inside the
   Metal view, an icon atlas, and the display-only keycap as the fallback.
