# Key releases escaped hidden sequences

A macOS event capture showed N and P releases with no corresponding
presses. This also reproduced with a handwritten config on upstream
Kanata at `bad1e1f0` and KeyPath’s bundled revision `0143210b`.

```kbd
(defcfg process-unmapped-keys yes)
(defsrc 0 n p esc lsft)
(deflayer base (sequence 100 hidden-suppressed) n p scnl lsft)
(defvirtualkeys out z)
(defseq out (n p))
```

Tap 0, N and P with 20 ms between keys. The only output should be a
Z press and release. Both engines first sent N up and P up. In the fork,
holding N through the timeout could also type N repeatedly when managed
repeat was enabled. Mapping the destination to ⌘P could drop the P if
the virtual action ran while the hidden P still counted as down.

## Cause and fix

Kanata compares successive logical key sets to decide which releases
to send. The matcher withheld presses but left them in that previous
set. Removing the keys from the layout as soon as they were pressed
would break sequences that need a held modifier, such as `S-(n p)`.

The engine now remembers only the presses it withheld. A hidden key
stays available for matching and stays out of repeat handling even
after the sequence ends. When it lifts, the engine retires it before
computing releases. A successful match consumes the actual keys,
including the original side of each modifier. A destination can reuse
a consumed key immediately. KeyPath now emits direct actions for
shortcuts such as W C → ⌘C.

## How to verify

- Check the entire output stream in Kanata’s sequence simulator tests
  and KeyPath’s `LeaderSequenceRuntimeTests`. Checking only presses
  misses the original problem.
- Hold Shift before Leader. Complete a path, overlap the keys, cancel,
  miss a key or hold a prefix past timeout. Type another letter before
  releasing Shift. Check that only the intended output and the letter
  appear, with Shift held through both.
- Check that W C → ⌘C releases Command before the next letter. Verify
  delayed replay still types an incomplete sequence once and visible
  mode still sends its original presses and backspaces.
