# KeyPath 1.7 · Editing one key in Mapper

December 13, 2026 · Implementation proposal based on [KeyPath at 56e841c50](https://github.com/malpern-labs/KeyPath/tree/56e841c50), the [roadmap](keypath-1.5.2-and-1.6.md#after-16--proposal), [Oryx recommendations](oryx-recommendations.md) and [Field Guide direction](https://malpern.github.io/keypath-field-guide/mapper/#lab). This is a source review. The first step below verifies the current signed UI.

**Ship the smallest complete interaction first.** Select F, choose **Add Behavior → Hold**, then record or find Control in the existing output keycap. The new Hold row is selected immediately. Tap remains visible, including an unchanged F or a previously assigned Escape. Removing Hold preserves Tap. Undo restores both. The same two keycaps edit every supported row.

See the [settings roadmap](settings-roadmap.md) for shortcut editing, contextual tips and the conditions for retiring the separate capture experiment. The [overlay plan](overlay-1.7.md) covers drawing speed and the side panel. The [release plan](keypath-1.7.md) sets the order of everything in 1.7.

## What actually changes

[OverlayMapperSection](https://github.com/malpern-labs/KeyPath/blob/56e841c50/Sources/KeyPathAppKit/UI/Overlay/OverlayMapperSection.swift#L122-L365) already has the pair, recording and output picker. Its input popover combines behavior selection, app scope and an availability-gated keyboard section. **Everywhere already exists.** Move behavior creation outside the popover and use its existing scope choices in a compact scope-only control. Keep the keyboard overlay, layer selector, keycaps, arrow, reset, status line, app indicators and pack ownership.

For a single tap, show the existing pair with a quiet scope summary above it and one **Add Behavior** menu below. Choosing a compatible behavior inserts a pending row alongside Tap and focuses the existing output editor. No suggestions panel or second action chooser. Use a compact native two-column list for behavior and action. Show a selected row, bounded height, scrolling and a count when needed. Keep one removal action for the selected behavior and a separate whole-mapping reset. Timing appears on request for the relevant assignment.

## Implementation order

1. **Record the baseline and write failing cases.** Compare the actual overlay and the standalone Mapper entry point. Capture small-window and standard layouts. Extend MapperConflictAndSaveTests, MapperMultiTapTests, MapperViewModelAppSpecificTests and MapperSaveIntegrationTests with identity Tap, custom Tap, a pack-owned key and app-only rules. Establish that observing or selecting a row cannot write anything.
2. **Give the editor one selected assignment.** Adapt BehaviorSlot, selectedTapCount and selectedTapOutputMode into one selection that distinguishes Tap, Shift, Hold, Combo and a numbered tap. Derive rows from the saved mapping plus one draft. Preserve the real tap even if there is no explicit rule. Key a pending edit by input, layer, scope, rule identity and revision. Cancel recording and discard late picker callbacks after changing any of them. Preserve the existing numbered-tap representation until tests prove it round-trips. Never renumber Triple Tap when clearing Double Tap.
3. **Make each edit atomic.** [Current save logic](https://github.com/malpern-labs/KeyPath/blob/56e841c50/Sources/KeyPathAppKit/UI/Mapper/MapperViewModel+RuleManagement.swift#L9-L143) chooses macro, combo, dual-role or tap dance in priority order. Reject unrepresentable combinations before changing a rule. Start with Tap + Hold and Tap + Double Tap independently. Block Hold + Double Tap until both survive generation and reopening together. Preserve Shift output and timing or refuse the edit. Removing the last behavior above an identity tap must remove the owned customization and restore the baseline. Reuse the existing undo path for the whole prior mapping. Require successful persistence and reload before claiming success.
4. **Connect the existing editor.** In OverlayMapperSection and its Computed, Lifecycle and AppMappingIndicators extensions, replace the behavior section with the menu and row selection. Route recorder, searchable picker, held-layer replacement and clearing through the same selected assignment. Consolidate the capture and lifecycle autosaves so a completed selection commits once. Escape, an empty choice or a declined conflict commits nothing. Show the existing status line on failure. Keep Reset distinct from removing a row.
5. **Add guidance after success.** Offer a dismissible **Try It** only for a newly saved additional behavior. For F held as Control, rehearse a tap and F + P in isolated sample text. Use the real tap and modifier side. Practice never executes shortcuts or launches anything. Remove stale help on scope or key change, undo or removal. Keep it available on request. Explain tap delay before adding Double Tap.
6. **Verify the signed candidate.** Repeat selection, editing, cancellation, scoped removal and undo after relaunch. Exercise Tab, arrows, Return, Escape, VoiceOver labels and focus restoration. Test long localized labels, small windows, recording animation and scrolling. Compare unaided Caps Lock → Escape, launching Mail and selecting a broken key by click against the baseline. Aim for direct replacement within one minute. Separately observe whether people discover Hold, recall both actions and remove only one.

## Output capability checks

For each proposed **behavior × output × scope**, record picker and recorder availability separately, serialized rule, generated Kanata, worker admission, observed down/repeat/up, clear, undo and relaunch. A label or successful parse alone is insufficient. Hide unsupported additions or explain the limitation. Never apply them to Tap by fallback.

| Output | Required examples and failure checks |
| --- | --- |
| Key, chord, modifier | Preserve custom Escape while editing Hold. Record left and right Control separately. Verify a held chord, release order, repetition and no stuck modifiers. Test an overlapping second key. |
| Layer | Distinguish switching from momentary activation. Exercise the existing held-layer replacement confirmation, cancellation and return to the original layer on release. |
| System action and app | Verify a single invocation per intended trigger, correct identity after reopen and no duplicate effect on key-up or repeat. Use a fake invoker for automated tests. |
| URL, folder and script | Preserve destination and permission failures. Use disposable destinations and injected launchers. Ensure picker cancellation and rehearsal never dispatch. |
| Macro and Combo | Check ordered output, participants, timing and cancellation. Keep existing editing available. Withhold combinations that would replace a sibling in the current save branch. |
| Double or Triple Tap, Shift | Test taps inside and outside the window, ordinary typing, shifted symbols and clearing an intermediate step. Never silently collapse a later step into an earlier one. |

## Scope and experimental work

**Initial release scope.** Everywhere or the current app selection applies to the entire mapping. Keep app-only replacements working. The app-specific save returns before advanced behavior is built, and [the app keymap writer](https://github.com/malpern-labs/KeyPath/blob/56e841c50/Sources/KeyPathAppKit/UI/Mapper/MapperViewModel+AppKeymapIntegration.swift#L30-L60) replaces by input within an app. Block scoped additions until a lossless write and reload are demonstrated. Never broaden a restricted rule. No migration project.

**Parallel research.** Keep keyboard scope gated and Input Monitoring optional. In the prototype, the same scope popover has App and Keyboard pop-up menus. Show the actual connected device name in a compact summary. Clearing one filter preserves the other. Everywhere resets both. A disconnected device stays named and inactive. No matrix in the UI.

Test one Safari-only keyboard restriction across Safari and TextEdit on both keyboards, reverse devices, then repeat with a custom tap and hold. Match at key-down and release the original action across app switches. Preserve existing global, app-only and keyboard-only mappings. Prefer the exact pair, surface ties between single filters, and restore the previous rule on removal. Require simultaneous same-key presses, disconnect, reconnect, revoked access and latency evidence under [ADR-048](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-048-opt-in-per-keyboard-rules.md). Keep combined scope experimental until those checks pass. Swap and broader pack changes remain separate follow-ups.

The [Corne and MacBook walkthrough](corne-walkthrough.md) separates browsing a saved QMK keymap from testing a shortcut on one keyboard. The read-only view can be evaluated while input attribution is under study.
