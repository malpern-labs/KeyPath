# Shortcut hints

The [sequence editor](../../guides/sequences.md) saves complete paths and
one-shot destinations. Shared prefixes form the branches. The destination
rule owns its key mappings. The HUD has no editable copy of this tree.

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
