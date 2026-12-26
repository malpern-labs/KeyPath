# Leader shortcut tree and hints

The user guides cover [choosing a Leader](../../guides/leader-key.md),
[editing the tree](../../guides/sequences.md) and [browsing the HUD](../../guides/shortcut-hud.md).

## Editing and practice

The [sequence editor](../../guides/sequences.md) projects one draft of
SequencesConfig into an outline. A named group labels a shared prefix.
Only complete paths compile into defseq. Each ends in a typed KeyAction
or a one-shot link to an enabled layer. The editor and HUD use the same
ShortcutCatalog for labels and ShortcutHUDView for the preview. Practice
only changes local selection and never invokes actions.

Kanata tracks the keys it withholds during a hidden sequence. It keeps
them available for matching, skips their releases and repeats, and lets
a destination reuse a consumed key immediately. For example, W C can
send ⌘C directly. The generator writes the action as a virtual key without
an extra tap dance. See [hidden sequence events](../bugs/2026-12-23-hidden-sequence-releases.md).

A linked layer inherits its original mappings. The first local edit causes
the generator to emit a private one-shot layer for this path. It reuses the
resolved outputs for unchanged or moved keys, including their modifier
variants. The saved data records only moves, removals and replacements.
Restoring the link removes those edits. Holding Leader and other links
continue to use the original layer. Quick Launcher retains its own editor.
The keyboard overlay reads the private layer's actual mappings, labels
it **Leader Shortcuts**, and leaves it out of the layer picker.

The new editor reads existing layer links. A build from before the tree
editor cannot decode groups or direct actions, and would ignore local
overrides. Restore a matching rules backup before rolling back the app.

Handwritten paths come from the existing preservation guard and remain
read-only. A shared parent stays in place while adjacent managed children
remain editable. The save pipeline rechecks the source and validates the
combined configuration independently of the editor.

## Entering the tree

The Sequences row and its **Edit Tree…** button open the same editor.
Sequences is a registered pack, so the expandable row content never
appears. Pack entry points, including the command palette, route to
`keypath://settings/rules/leader-shortcuts` through Settings navigation.
The ordinary `settings/rules/sequences` link still focuses the row.

The generator binds a single Leader. When there are active editor paths,
Caps Lock, Right Control and Right Option start matching on tap. Their
hold action still enters Navigation. Space, Tab and Backtick retain their
literal tap. On a deliberate hold, Navigation stays active while held and
a nested `tap-hold-press` starts matching on release only if no other key
was pressed. Its maximum hold time disarms that release after 65,535 ms.
An immediate second press after a literal tap can still become a hold.
This takes precedence over keeping Navigation active for one more key,
which would otherwise intercept the first path key.

The separate trigger from the pre-release editor is retired. Its stored
value is ignored. Paths saved by 1.5.2 lose the leading Space that stood for
Leader, unless the shorter path would clash with another. Paths saved since then
keep every key. See [updating from 1.5.2](../bugs/2026-12-23-sequence-generation.md#updating-from-152).
Ordinary F17 mappings and handwritten bindings remain independent.

Kanata resolves both gestures inline with the rest of its event queue.
`LeaderSequenceRuntimeTests` exercises typing rolls, queued paths, repeated
navigation, prior-idle protection and chord processing in the simulator.
The [save pipeline](../architecture/configuration-save-pipeline.md) keeps
handwritten paths intact.

## Where the choices come from

- `ShortcutCatalog` indexes names and enabled mappings when rules change.
  Each [engine update](../kanata-fork/tcp-overlay-events.md#seqstate)
  supplies the valid keys, their order and any selection. Keep unknown
  choices in place so an unlabeled handwritten path cannot move the cursor
  onto a different action. A generated one-shot destination continues
  on the same surface, even with both automatic layer displays enabled.
- Ordinary layers still use `LayerKeyMapper` and `HUDContentResolver`.
  The compact reference and sequence hints both render `ShortcutPage`
  with `ShortcutHUDView`. The controller preserves key highlights, hold
  labels, Vim terminology, terminal scoping and specialized views.
  The launcher retains its own grid, activation and actions.
- The [General settings](../../guides/general-settings.md) separate hint
  visibility from the Leader’s actual hold and one-shot behavior. Only
  the latter rewrites configuration. A manually opened keyboard stays
  under user control. As a pre-release change, the single layer display
  choice replaces the old hold-only switch without migrating its value.
  The default is Off. Sequence hints are enabled independently.

## Typing, browsing and dismissal

`SequenceHintTimeline` uses a monotonic deadline measured from receipt.
The first reveal waits for a pause, capped at half the remaining timeout.
A later keystroke before reveal replaces the pending page. Once visible,
the next page appears immediately. A selected row also reveals immediately.
An active sequence takes precedence over an ordinary layer list or the
backtick cheat sheet so browsing always reveals the selection. A missing
final event cannot leave a list on screen. Cancellation tokens
keep an old fade from ordering out a newer page. Reduce Motion removes
directional transitions.

Kanata handles unmodified browsing keys when it dequeues physical events,
so preceding actions have taken effect even in a burst. Explicit mappings,
chords and modified input keep their normal handling. Up and Down wrap,
Right opens a branch, Left restores the previous selection, Return takes
the selection and Escape cancels. A first Return on a leaf selects it
before execution. A browsing key grants 30 seconds of idle time. Ordinary
typing and new one-shot layers keep their configured deadlines. The engine
owns paired releases even after the menu closes. If browsing disconnects,
the remaining time is capped at the ordinary sequence or layer timeout.
No output depends on a round trip through the UI.

## Regression checks

- `ShortcutHUDTests` and `KanataSequenceTests` cover fast paths, stale
  messages, both appearances, branch labels, cursor order and layout.
- `OverlayLayerRevealPolicyTests` covers automatic versus manual windows.
- The bundled engine’s sequence simulations cover binding precedence,
  return to parent, subscription lifetime and overlap. The host bridge
  runs complete typed and browsed paths without a UI reader.
