# KeyPath 1.7 · One-handed Home Row Mods shortcuts

December 24, 2026 · Proposal. Nothing here is built. It may stop at step 2.

**Goal.** With your right hand on the trackpad, press ⌘C, ⌘V or ⌘F using only
your left hand on the home row.

**Recommendation.** Try holding a modifier past the timer first. It needs no new
engine feature and covers Copy. Add Kanata's `roll` action only if a typing trial
shows people want the letters it unlocks, such as V, T, R and F.

## What stops this today

Home Row Mods defaults to opposite-hand activation. A second key from the same
hand counts as typing, and an expired timer types the letter. Holding F and
pressing C therefore types “fc”. This is deliberate. It keeps fast typing clean.

Even without that rule, F is held by your index finger. That finger also types
R, T, G, V and B, and F itself. You can't press them while holding F.

## What Roll adds

`(roll $tag $action)` keeps a modifier on after you release its key, for as long
as another key with the same tag is held. The second key can be an anchor that
does nothing else. Upstream added it in
[jtroo/kanata#2268](https://github.com/jtroo/kanata/pull/2268). It is already in
our bundled engine. The session bridge refuses it, because `action_supported`
rejects every action it does not list.

For Paste: hold **F**, hold **A**, release **F**, tap **V**, release **A**.

## What the simulator showed

Run December 24 with the simulator in the installed app (Kanata `be665894`).
F is Command with a 150 ms window. A and G are anchors with the same timer.
Except where noted, results are for `tap-hold-opposite-hand`.

| Case | Output |
| --- | --- |
| Default setting, hold F and G, release F, tap V | `f g v`. **Roll never starts.** |
| `(timeout hold)`, no Roll: hold F 300 ms, tap C | ⌘C |
| `(timeout hold)`, no Roll: hold F 100 ms, tap C | `f c` |
| Roll, A as anchor: V, then F itself in a second run | ⌘V, ⌘F |
| Roll, G as anchor: V twice | ⌘V, ⌘V |
| Roll, anchor pressed 50 or 120 ms after F | Types letters |
| Roll, anchor pressed 160 ms after F | ⌘V |
| Roll, D as anchor while D is Option | ⌥⌘V. **Wrong shortcut.** |
| Roll, release the anchor while V is down | V and Command both release |
| Quick overlapping f, g | `f g` |
| F or A held 250 ms alone, then released | **The letter is lost.** F also sends a bare Command press. |
| F held 200 ms within the 150 ms fast typing pause | `f` |
| F, then J on the other hand | ⌘J, as today |
| On Release mode: one-handed Paste, two-handed ⌘J | Both work |

These are timed key events, not people typing. They show what the engine does with
a given rhythm. They say nothing about whether the rhythm is comfortable.

## What this means for the design

1. **The timer option matters more than Roll.** `(timeout hold)` is required either
   way and gives one-handed ⌘C alone. KeyPath does not generate it today.
2. **It has a real cost.** Slowly pressed letters disappear after a pause. Today the
   same press types the letter. This must be opt-in and off by default.
3. **Keys that carry a modifier can't be anchors.** They add their own modifier.
4. **A is the best first anchor.** **Just Command** and **Shortcuts** leave it free,
   and your pinky can hold it. **Full Home Row** uses A for Shift, so it has no
   obvious anchor. Space also worked in the simulator, but it is the default Leader
   and holding it opens Navigation. G uses the same finger as F.
5. **The physical Command key already works with one hand.** This feature has to beat
   reaching for it with your thumb. That is the question for the trial.

## Steps

### 1 · Type with it, without shipping anything

Write a hand-made configuration for each option and run it with standalone Kanata
in a disposable guest, or on a spare keyboard. The bridge refuses Roll, so
KeyPath itself can't run it yet. Compare, over several days:

- today's default
- `(timeout hold)` alone, with a 150 ms and a 200 ms window
- `(timeout hold)` with Roll and A as the anchor
- the physical Command key

Count lost letters, accidental shortcuts and missed shortcuts. Note which one you
reach for without thinking.

### 2 · Decide

- **Stop** if the physical Command key wins, or if ordinary typing loses letters.
- **Ship the timer alone** if Copy, Cut and Select All cover most of the use. Go to step 3
  and skip step 4.
- **Add Roll** only if V, F, T or R comes up often enough to learn the anchor.

### 3 · Holding a key past the timer

- Add one optional field to `DualRoleBehavior` and `HomeRowModsConfig`. Missing means
  today's behavior, so saved rules need no migration.
- Render `(timeout hold)` in `KanataBehaviorRenderer.renderDualRole` for both
  opposite-hand variants.
- Offer one switch in the Home Row Mods timing details, only when opposite-hand activation
  is on. Suggested wording: **Use shortcuts with one hand**. Say that holding a letter too
  long will no longer type it.
- Make Tune Typing measure lost letters, or dim it while the switch is on. Its replay must
  use the same option.

### 4 · Roll

- Accept `Action::Roll` in the session bridge only when its contents are already
  supported: a key, nothing, a held layer or several of these. Test refusals too.
- Model it as part of the hold, not as raw Kanata text. Use one tag per hand.
- Let the user turn A into the anchor when it has no modifier. Hide the choice in
  **Full Home Row** and with layers.
- Show the anchor on the keyboard overlay, and keep Command lit after F is released.
  Check first which events the overlay receives when a rolled modifier stays on.
- Explain it in the Home Row Mods guide with one example, Paste.

## Checks before release

- Unit tests for generation, saving, reopening and an unchanged default configuration.
- Simulator cases for every row in the table above, run through the real generator.
- Modifiers must not stick when you switch apps, lock the screen, sleep, reload rules,
  or lose the worker while an anchor is held.
- Leader, Caps Word, chords and Home Row Layer Toggles keep working beside it.
- A signed guest and the USB fixture for real key timing, then human typing on the Air
  and the Mini.
- Turning the switch off restores the exact previous configuration.

## Not planned

- Changing the default for anyone who already uses Home Row Mods.
- Rolling layers. The engine supports it, but there is no user request yet.
- An anchor for Full Home Row, until the trial suggests one.

## Try the cases yourself

```lisp
(defcfg process-unmapped-keys yes concurrent-tap-hold yes tap-hold-require-prior-idle 150)
(defhands (left q w e r t a s d f g z x c v b) (right y u i o p h j k l ; n m , . /))
(defsrc a f)
(deflayer base
  (tap-hold-opposite-hand 150 a (roll left XX) (timeout hold))
  (tap-hold-opposite-hand 150 f (roll left lmet) (timeout hold)))
```

Paste, as simulator input:

```text
d:f t:200 d:a t:200 u:f t:50 d:v t:40 u:v t:50 u:a t:300
```

Run it with
`/Applications/KeyPath.app/Contents/Library/KeyPath/kanata-simulator -c roll.kbd -s paste.txt`.
