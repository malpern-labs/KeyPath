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

Now the engine still receives every press of a modifier that every layer
leaves as itself. When the engine has nothing in flight (no undecided tap-hold
key, queued input or timed state, per `Kanata::is_idle`; an input sent in the
last 10 ms counts as in flight) and no other engine key emits that modifier,
the hardware event also passes through and the engine's replay of it is
dropped. Otherwise the replay is posted, as before, so the engine keeps the
order: Shift lifted before a pending home-row key resolves still capitalizes
it, and keys typed after it do not. Because the engine sees every press,
tap-hold-press, `fork`, `switch` and shared modifier outputs (a hyper key
emitting the same modifier) behave as before. Overrides and chords keep the
plain replay route.

`Kanata::is_idle` does not see inputs still in the bridge's channel, so the
10 ms window is the guard against a press passing ahead of an earlier key. If
the engine thread falls further behind than that (heavy load), such a key can
come out with the wrong case. The dropped replay itself is safe under lag: it
is given up only once the engine's own state shows the transition processed.


## Physical both-Shift Caps Word trigger (#1651)

The optional second trigger observes physical left/right Shift transitions only,
after software input and the worker's own tagged output have been excluded.
It fires once on entry to both-down and rearms when either physical Shift lifts.
Neither Shift acquires a mapping. Home-row Shift outputs cannot trigger it.

The worker enqueues a session virtual-key command after the second Shift event,
using the same bounded, nonblocking FIFO as physical input. The processing loop
resolves `kp-physical-both-shift-caps-word` in the live config; absence means off,
including after a reload. This avoids a TCP round trip or engine lock in the tap,
and prevents a later letter overtaking activation. A full queue, a contended
channel, or an older bridge drops this optional request without stopping the
runtime. It is never retried later, which could capitalize unrelated typing.
Hardware input keeps its existing fail-open policy.

Native identity routing uses `is_modifier_sequencing_idle`, which preserves all
of `is_idle`'s constraints except the Caps Word timer. Full idle remains in use
for the engine loop and replay expiry, so Caps Word still receives timer ticks.
An undecided hold, one-shot, macro or repeat still prevents a native modifier
from overtaking engine work. Backup Caps Lock behavior is independent.

Live acceptance still needs a person: with the option enabled, activate Caps
Word, hold Aqua Voice's left Control + left Shift shortcut until release, and
paste its transcript into a scratch document. Also check normal Shift typing
and Shift+click with Caps Word on and off. Automated queue/state checks do not
establish Aqua Voice's behavior.
