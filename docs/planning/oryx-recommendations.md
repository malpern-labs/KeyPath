# What KeyPath can learn from Oryx

December 13, 2026 · Design reference for [KeyPath 1.7 and later](keypath-1.5.2-and-1.6.md#after-16--proposal)

**Keep the keyboard familiar.** A person should be able to look at F, tell what it does, add a second action, try it safely and remove just that action. Keep a simple replacement as quick as it is today.

## What the comparison establishes

The [Field Guide study](https://malpern.github.io/keypath-field-guide/#method) followed one task on a ZSA Voyager layout in Oryx. The researcher assigned left Control to a hold on F, reopened the key and removed the hold. The captures establish what the editor displayed. They do not establish firmware behavior, learning speed or user preference. The KeyPath comparison used 1.5.1 materials. Repeat the baseline on the current app.

| Observed in the [Oryx sequence](https://malpern.github.io/keypath-field-guide/#compare) | Principle for KeyPath | Design consequence |
| --- | --- | --- |
| F stayed visible while the hold was being assigned. | Preserve the original action during an edit. | Keep the pair fixed. Show the existing tap while choosing a second output. Cancel discards only the draft. |
| A small text link introduced Held. | Make additions discoverable without showing empty slots. | Use one labeled Add Behavior menu below the pair. Keep it outside Tap and reachable by keyboard. |
| Search distinguished left and right Control. | Make common choices quick and exceptions possible. | Offer modifier shortcuts inside the usual picker. Show the resolved side. Preserve an explicitly chosen side when editing. |
| Advice about Chordal Hold appeared after the modifier assignment. | Teach when a decision becomes relevant. | Offer a short practice prompt after a successful change. Use KeyPath’s actual settings and vocabulary. |
| F gained a second legend after closing the editor. | Make the keyboard useful for recall. | Check that the existing overlay and hover explanation agree with the saved assignments. Preserve the original letter. |
| Reopening showed two independently clearable actions. | Put removal beside the affected action. | Use an explicit Clear Hold Only action. Keep whole-key reset separate. Verify with a customized tap so a silent reset cannot pass. |

## 1.7 decisions

### One way to assign an output

Add Behavior chooses **when**. The output keycap, recording and searchable picker choose **what**. The picker stays in the same place when the selected assignment changes. Insert and select the draft row immediately. Focus the right keycap in the original pair. Show the full supported picker on request and omit separate suggestions. Cancel removes only the draft.

| User task | Expected experience | Evidence required |
| --- | --- | --- |
| Replace Caps Lock with Escape | Record Escape directly. No extra step, table or tip. | Compare with the current app, including selection without pressing a broken key. |
| Add Control to F on hold | Keep Tap → F visible. Show both rows immediately. Record Control with the right keycap or use its picker. | Reopen and predict both outputs. Check press and release, then type F alone. |
| Hold Space for navigation | Select a layer through the same picker. Identify what changes while held. | Check that releasing Space leaves the layer and tapping still types a space. |
| Double-tap A for Escape | Offer the action only for supported combinations. Explain any delay before committing. | Verify single and double taps near the timing boundary and after relaunch. |
| Replace a pack-owned hold | Name the old action, owner and affected assignments before applying. | Cancel without changes. Undo restores both the old behavior and ownership. |

The [Mapper audit](https://malpern.github.io/keypath-field-guide/mapper/#audit) informed the interaction. Treat every trigger and output combination as a capability to verify. A visible output in Tap alone does not prove support in Hold.

### Guidance at the right moment

1. **Before a consequential change**, show what will be displaced or delayed. Never let dismissal of a teaching tip suppress a conflict warning.
2. **After a successful assignment**, offer one inline example using the actual key, action and scope. For a Control hold on F, try “Tap F to type f. Hold F with P to move up a line in the sample.” Use that example only when the tap still types f and the sample demonstrates that movement.
3. **On Try It**, keep the exercise inside KeyPath. Show the intended result in sample content. Label simulated output. Never execute a script, launch an app or send a shortcut to another app. Keep live verification separate.
4. **On dismissal**, preserve focus and the mapping. Do not repeat the tip on reopen. Keep practice available on demand. Discard stale prompts on selection, scope, undo or mapping changes.
5. **If practice feels wrong**, let the user choose the problem before exposing relevant timing settings. Counts cannot establish intent. Keep adjustments manual.

The [Field Guide findings](https://malpern.github.io/keypath-field-guide/#findings) connect Oryx’s advice to KeyPath’s existing first-run exercise. The rehearsal and dismissal rules above are KeyPath proposals.

## Future experiments

These are candidates for later iterations. The broader comparisons and KeyPath’s own workflows inspired them. The Oryx study did not test these features.

| Candidate | Smallest useful experiment | Decision criterion |
| --- | --- | --- |
| Overlay recall | Keep Normal as default. Try a temporary My Changes view highlighting custom assignments and an Explore view revealing a held layer. | Can someone find a forgotten shortcut faster without obscuring ordinary typing or requiring Mapper? |
| Read-only pack previews | In the catalog, preview Home Row Arrows on the overlay. Show what holding F reveals and which existing holds would change. Borrow the inspection idea from the [MoErgo comparison](https://malpern.github.io/keypath-field-guide/#method). | Can someone predict the affected keys and conflicts? Closing must leave the active configuration and worker untouched. |
| Shared practice examples | Reuse a small exercise across packs, onboarding and Typing Feel. Compare same-hand and opposite-hand sequences, repeat and layer release. | Can people explain the outcome and identify a mismatch without opening advanced settings? |
| Pack-level undo | Preview displaced rules and restore the complete previous set in one undo. | Verify ownership, conflicts and outputs after reload failure and relaunch. |
| Guided typing adjustments | Compare a user’s intended passage and shortcuts with observed results in an opt-in session. | Require fewer accidental shortcuts without more missed shortcuts or unacceptable delay. Never infer intent from passive stats. |

## Review checklist

- Compare direct remapping and adding a hold in alternating order. Record time, help needed, prediction errors and accidental changes. Include a plain F and F already mapped to Escape.
- Test keyboard-only editing, VoiceOver announcements, reduced motion and a short window. A selected row must be identifiable without color. Return focus to the originating control after cancellation.
- Verify removal, undo, failed saves, app scope and relaunch against the saved configuration and actual output. Treat simulated rehearsal as a separate result.
- Keep the [broader research sample](https://malpern.github.io/keypath-field-guide/research/) in perspective. It identifies useful tasks and edge cases. It cannot rank demand for these features.
