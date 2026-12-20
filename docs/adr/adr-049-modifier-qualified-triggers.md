# ADR-049: Modifier-Qualified Triggers

**Status:** On hold
**Date:** 2026-12-19
**Related:** [1.6 planning, Karabiner importer](../planning/keypath-1.5.2-and-1.6.md)

## Status note, 2026-12-19

On hold, decided the day this was written. The mechanism below is against the
grain of the engine at every layer, and Karabiner import is a small part of
KeyPath.

- Each open question below is a symptom of the mismatch between Kanata's
  position-based model and Karabiner's event-based one, not a detail to settle.
- Step 1 was built and parked. It is on the unmerged branch
  `feat/typed-modifier-trigger` (commit `40adcca7`). It passed its focused
  tests; its full test gate was stopped before finishing. It has no user value
  without the later steps, so it was not merged.
- The 1.6 left Command shape stays as shipped. No further required-modifier
  shapes are planned.

**Preferred direction if import coverage is wanted later: translate, do not
emulate.** About 19% of required-modifier rules are Hyper setups, and about 26%
of all rules use variables as layers. Both are layers under another name, and
layers are what Kanata and KeyPath do natively. Importing "Caps Lock to Hyper,
Hyper + J to Down" as a KeyPath layer on Caps Lock is not identical to
Karabiner, but it is what a KeyPath user would build by hand, and it needs no
engine primitive, no bridge change and keeps the native modifier path.
Prototype that on a few real configs before committing to anything.
Single-modifier shortcut remaps (Control + key, fn + key) stay skipped with a
reason; that is an honest limit of a Kanata-based tool.

Revisit the decision below only if modifier-qualified triggers become a
KeyPath feature in their own right, not for import coverage.

## Context

KeyPath cannot express "this key, while these modifiers are held" as a trigger.
Kanata is position-based: each physical key has one action per layer, modifiers
are ordinary keys, and a trigger is always one physical key. Karabiner is
event-based: every rule matches a key plus the current modifier state.

Kanata's existing tools each approximate a modifier-qualified trigger and each
misses in a different way.

| Tool | How it matches | Where it falls short |
| --- | --- | --- |
| Layer on the modifier key | Physical modifier key switches layer | Changes what the modifier key itself does; collides with Home Row Mods and tap-hold |
| `defoverridesv2` | Output state | Blind to the source key: an A produced by another mapping is rewritten too |
| `fork` (used today for `shiftedOutput` and `ctrlOutput`) | Active keys | Picks an output but leaves the modifier held |
| `switch` on `(input real …)` | Physical modifier key | Not the effective state; needed a new action to hide the modifier |

1.6 shipped one shape with the last tool (#1772): left Command plus a letter or
digit, Shift optional, to one letter or digit. It behaves like Karabiner on
every row captured live, but it does not generalise:

- **Rule model.** The trigger is a raw Kanata string on the plain key. Conflict
  detection, the rule editor and the importer cannot see that it means "left
  Command + A". The model already has two other one-off fields for the same
  idea, `shiftedOutput` and `ctrlOutput`.
- **Engine.** It reads the physical left Command key. Karabiner reads modifier
  state after its other rules have run. The two agree only while nothing else
  remaps or produces a modifier, so the importer refuses the trigger whenever
  another imported rule does. Rules added later are not re-checked.
- **Session bridge.** `left_command_trigger` admits one exact parsed condition.
  Another shape needs another hand-written pattern, its own simulator tests and
  its own live run.
- **Native modifier path.** A config containing the trigger keeps every modifier
  in the engine and loses the native single-press path.

Measured on 2026-12-19 over 212 public personal `karabiner.json` files (one per
GitHub repository) and Karabiner's rule gallery (843 files):

- Required modifiers are in 48% of personal rules and in the configs of 51% of
  users who have complex rules. They are 37% of the importer's skips.
- 73% of required-modifier rules need one modifier. Control and fn lead.
  About 19% are a four- or five-modifier "Hyper" set.
- The shape shipped in 1.6 is rare in both samples.
- Unsupported conditions are the other large group of skips (37%), mostly
  variables used as layers (26% of personal rules use a variable condition).
  They are out of scope for the mechanism below; see the status note.

Karabiner import is a small part of KeyPath. The reason to do this at all is
that "remap this shortcut" is a natural request with or without Karabiner, and
the typed trigger is what lets the rest of KeyPath understand such a rule.

## Decision (on hold)

Do not add further modifier-trigger shapes by extending the 1.6 pattern.
That part stands. The rest describes how to build the feature if it is ever
wanted: build it once, in three parts.

1. **A typed trigger in the rule model.** A mapping's trigger is a key plus
   three modifier sets: required, optional and forbidden. A missing trigger
   means today's behaviour. `shiftedOutput`, `ctrlOutput` and the 1.6 raw
   string become cases of it. Conflict detection, the editor and the importer
   read the typed value, never a Kanata string.
2. **One engine primitive.** A single Kanata action that takes the three
   modifier sets and an output. It matches on effective modifier state at key
   down, hides the required modifiers for that press, restores them when
   another key is pressed or the trigger is released, and leaves optional
   modifiers alone. `unmod-consume` already does the hide-and-restore part;
   the new work is matching on effective state and taking the sets as
   parameters.
3. **Bridge admission by kind.** The session bridge admits the primitive
   wherever a plain key action is admitted and validates its parameters. The
   exact-pattern check from 1.6 is deleted.

Verification changes with it. Karabiner's own test cases
(`tests/src/post_event_to_virtual_devices/json`) give expected reports in a
machine-readable form. Port the relevant ones as simulator tests against the
primitive. A live lab run is then one sample per class of behaviour, using
`vm-lab keypath key-sequence`, not one run per shape.

### Order of work, each step its own PR

1. Typed trigger in the model, rendering the 1.6 shape through the existing
   action. No behaviour change. This alone gives conflict detection and the
   editor a real value to read.
2. Engine primitive with the ported Karabiner cases.
3. Bridge admission by kind; delete `left_command_trigger` and the importer's
   refusal list.
4. Importer maps `mandatory` and `optional` onto the typed trigger, widened in
   the order the corpus counts suggest: single modifier first, then Hyper.

Stop after any step if the next is not worth its cost. Step 1 is useful
without the others.

## Open questions

These need answers before step 2. They are decisions, not details.

1. **Native modifier path.** Should a config with any modifier-qualified
   trigger keep all modifiers in the engine, only the modifiers its triggers
   name, or none? Today it is all. A general feature makes this common, and the
   native single-press path exists for a reason.
2. **Effective state and tap-hold.** If Home Row Mods makes F act as Control
   when held, does "Control + J" fire when F is held? Karabiner says yes.
   Saying yes here means the primitive sees modifiers other mappings produce,
   and the order of evaluation has to be defined.
3. **Caps Lock and fn.** Karabiner counts both as modifiers. Kanata cannot read
   Caps Lock state, and whether the session capture sees fn has not been
   checked.
4. **Fork cost.** The primitive lives in `malpern/kanata` and is carried across
   every upstream update unless it is upstreamed. Whether upstream would take it
   has not been asked.
5. **Hyper.** A single-key Hyper trigger may map onto a Kanata layer without the
   primitive. If it does, it is cheaper and covers about a fifth of
   required-modifier rules.

## Consequences

- The 1.6 shape stays as shipped until step 3 replaces it. Its known
  differences from Karabiner stay documented in the planning doc.
- No new required-modifier shape is imported before step 2. The importer keeps
  skipping them with a reason.
- The rule model gains one concept and loses two ad hoc fields.
- Each engine change is carried in the fork.
- A config that uses the feature may lose the native modifier path, depending
  on open question 1.

## Alternatives considered

- **Keep adding hand-fenced shapes.** Rejected. Each shape costs a bridge
  pattern, simulator tests and a live run, and the importer's refusal list
  grows with every interaction found. A check against rules already in KeyPath
  was tried and dropped for this reason.
- **Match in the worker, outside the engine.** The worker sees real modifier
  state, but the logic would be split between Swift and Kanata and could not be
  run in the simulator, which is where most of the evidence comes from.
- **Translate every rule to layers.** Idiomatic Kanata, but it redefines the
  modifier key for the whole config and collides with tap-hold on that key.
  Still worth testing for the Hyper case (open question 5).
- **Do nothing beyond 1.6.** Reasonable if demand is low. The importer already
  explains each skip, and since #1774 it no longer fails whole files.
