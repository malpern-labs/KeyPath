# Aqua Voice ends a held Control+Shift trigger with KeyPath active

Aqua Voice's left Control + left Shift hold-to-record shortcut stopped while
both keys were held. On the MacBook Air, the issue reproduced with only KeyPath's
default macOS Function Keys collection enabled. Pausing KeyPath restored a
3.7-second hold. Resuming it brought back the immediate release.

A modifier-only trace recorded the two hardware presses 0.26 ms apart. The
session event stream then received a replacement Control-only event from
KeyPath after both keys were physically down, followed by the Shift event
about 9 ms later. This confirms the event ordering. Aqua Voice's own release
predicate was not inspected.

The session bridge now preserves native events for implicit identity modifiers
in a single stateless layer, including the default Function Keys profile.
Explicit modifier inputs, competing modifier outputs, and configurations with
stateful actions keep their normal engine routing. The bridge reapplies this
policy when Kanata reloads the config. The tap keeps each in-flight modifier
press and release on the same route across a reload.

Regression tests cover the generated Function Keys config, deliberate modifier
inputs and outputs, tap-hold and layer dependencies, and live reload in both
directions. The Swift tests replay the four observed hardware flag values and
check modifier ownership across a reload. For live acceptance, hold left Control + left Shift with KeyPath
running, check that Aqua Voice stays active until release, then check that it
can paste the transcript into a scratch document.

## Configurations with layers or holds (November 2026)

The native route above applies only to a single stateless layer. With layers
or tap-hold keys, KeyPath still replayed every modifier, and Aqua Voice still
ended the hold. Tracing showed why. Aqua Voice's `AquaMacOSBridge` has two
keyboard event taps, one at the HID point and one at the session point. It saw
the hardware Control press at the HID tap and KeyPath's replay at the session
tap, and treated them as two presses. With KeyPath off, synthetic events showed
the same: one copy of each event held the shortcut, two copies did nothing.
Adding the held modifiers to the replay's flags did not help.

Now a modifier that every layer leaves as itself takes the native route
whenever the engine has nothing in flight: no undecided tap-hold key, queued
input or timed state (`Kanata::is_idle`, queried without blocking the tap;
inputs sent in the last 10 ms count as in flight). While a key is in flight,
modifiers keep the engine route, so a home-row key pressed before Shift does
not become a capital. A native modifier change that arrives while a key is in
flight is held back and posted after the engine emits that key, so Shift
lifted before a pending home-row key resolves still capitalizes it. Held-back
changes go out after one second at most, and at shutdown. Configurations with
`fork`, overrides or chords keep the old route, because those read held
modifiers inside the engine.
