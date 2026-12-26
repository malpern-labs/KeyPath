# KeyPath 1.7 testing and iteration plan

December 13, 2026 · Source review at [550f25d96](https://github.com/malpern-labs/KeyPath/tree/550f25d96) · [Mapper proposal](mapper-1.7.md)

**First milestone** — Select F, add Hold using the existing recorder or picker, remove just Hold and undo. Prove that the tap survives each edit, regeneration and reopening. Keep a plain key simple. Require the same checks before enabling another behavior or scope. This is a proposed test plan. No 1.7 timing or acceptance results have been collected here.

## Signed baseline · December 19

On macOS 27.3, File → Mapper in the signed c02df6c4 candidate showed the keyboard next to A → A, with Tap under the input and Keystroke under the output. The Home Row Mods row sat below. The VM frame captured the panel even though the automation window list omitted it. This establishes appearance only. Repeat with F selected and measure the first milestone above before judging the proposed interaction. Capture the whole guest frame when the panel is missing from window enumeration.

## Capability probe · December 22

Prework, run before any 1.7 code. A probe test on branch `1.7/behavior-capability-matrix` (not merged) drives `MapperViewModel.save` against the real bridge for F with five behavior setups, two taps (plain F and Escape) and 14 outputs: 140 combinations. For each it records the saved rule, the reloaded store, the generated line and an engine validation of the whole configuration. A control case confirms the validator refuses an unknown layer.

| Behavior added to F | Result for all 14 outputs |
| --- | --- |
| Hold | Saved as a dual-role rule. Store round-trips. Engine accepts. Tap kept, including a custom Escape. |
| Double Tap | Saved as a two-step tap dance. Store round-trips. Engine accepts. Tap kept. |
| Double Tap and Triple Tap | Saved as a three-step tap dance. Both kept. |
| Triple Tap with no Double Tap | **Collapses.** Generated as `(tap-dance 200 (esc  esc))`: the empty second step disappears, so the Triple action fires on the second tap. The stored rule keeps an empty step. |
| Hold and Double Tap together | **Double Tap is dropped without a message.** The save takes the Hold branch and reports “Saved”. |

Outputs covered: key, left and right Control, chord, Hyper, held layer, layer switch, app, system action, URL, folder, script, window action and macro.

What this does and does not show:

- Hold and Double Tap can each be offered for every output kind as far as saving, reloading and engine parsing go. That is the first three evidence columns of the capability checks, not the rest.
- It does not show live behavior. An app launch on Hold may fire once or repeat; a macro or layer switch on Hold may not release cleanly. Press, repeat and release still need the physical checks.
- The two bold rows are defects in the current save path, reachable today: the tap-count dialog offers Triple Tap directly, and the editor allows a Hold and a Double Tap on one key. Fix or block both before Add Behavior exposes them. The plan already calls for blocking Hold with Double Tap.

## Signed baseline · December 22

Signed `1f3a0246` on macOS 27.3, guest `cbx_ff1d19e248fc`, destroyed with cleanup result 0. With the inspector open, clicking F on the overlay showed F → F with **Tap** under the input and **Keystroke** under the output.

- Recording a key: clicking the output keycap and pressing X saved F → X at once and the overlay key showed X.
- Recording a chord: Shift-Command-K saved F → ⇧⌘K under the same rule ID, generated as `M-S-k`.
- The input menu lists Behavior (Tap, Hold, Shift, Combo) and Active App (Everywhere, Only in…). Choosing Tap opens “How many taps?” with Single, Double and Triple.
- Triple Tap: after choosing it and pressing Y, the editor showed **3× Tap → Y**, but no save was logged and the configuration still held only ⇧⌘K ten seconds later. The key press was synthesized by lab automation, so confirm by hand before treating this as a defect.

Keys were sent by automation inside the guest. Hold, Double Tap, the action picker, scope, undo and relaunch were not exercised in this run.

## Cancel, remove and undo · December 23

Built on the behavior-row prototype; not for merge until 1.6 is released.

Found while reading the capture and save paths:

- **Clearing Hold or Double Tap never saved.** It emptied the editor and left the rule in place.
- **Cancelling a Double Tap capture could save it.** The overlay saved whenever recording stopped with an action present, and the action updates while keys arrive.
- **Triple Tap never saved from the overlay.** Nothing watched its capture. This explains the Triple Tap observation in the December 22 baseline.
- **A Hold capture survived selecting another key,** so the next key press landed on the wrong key.
- **Triple Tap stayed in the editor for the next key selected,** where the save was then refused.

What changed: views save on a finished capture (`committedBehaviorCaptures`), never on a stopped one. Removing a behavior is one write that keeps the tap, the other behaviors, notes and Shift output, deletes the rule when only the plain key is left, and registers the existing Undo. Double Tap cannot be removed before Triple Tap. App-only rules and keys with a macro or combo offer no additions, with the reason shown.

Fixed December 25, with tests:

- A modifier pressed and released alone can be recorded as a Hold, left and right told apart.
- The output picker edits the row it was opened for, and its checkmarks show that row's action.
- Adding a behavior keeps the saved tap whatever it does, and changing Tap to an app, URL, folder, script, system action or layer keeps Hold and multi-tap.
- Escape cancels a multi-tap capture. The picker can still assign Escape.

Seen on screen December 25, in a macOS 27.3 VM with signed builds:

- Control pressed alone became F's Hold. Tap stayed F.
- Copy picked for Hold left Tap alone. Peekaboo picked for Tap left Hold alone.
- Removing Hold kept Tap, and Edit → Undo Remap brought Hold back.
- Escape during a Double Tap capture saved nothing. Double Tap then took an app from the picker.
- All of it survived a relaunch. Holding F sent the Hold action and tapping G typed g.
- App names and icons were missing on added rows, the keycap, the rules drawer and the hover card. Fixed the same day.

Also seen on screen December 25, in a macOS 27.3 VM (signed `41747ffd7`, then `e7c06b56f` with the fixes below; keys sent by the VM):

- Triple Tap is unavailable until Double Tap exists. With both set, one, two and three taps on F typed f, x and y. Taps about 260 ms apart or slower stayed single taps, as the 200 ms window intends.
- Double Tap's remove button does nothing while Triple Tap exists. Removing Triple Tap, then Double Tap, deleted the rule. Two undos brought both back.
- As a Hold: a URL opened in Safari, a folder opened in Finder, a script ran, and Nav was active only while K was held. The tap stayed in every case.
- All six keys were identical after a relaunch, and the URL still opened.

Fixed from that run, with tests:

- A script picked in the Mapper saved while scripts were off, so the key did nothing. The only message was a notification, which needs permission. The Mapper now asks to allow scripts first, as Quick Launcher does.
- Added folder and script rows read “Folder” and “Script”. They now show the name.
- The action picker was taller than the keyboard window at its default size, so Go to Layer could not be reached by scrolling. 1.6 has this too.

Still open:

- A physical keyboard.
- A native speaker's read of the Japanese.
- A long web address wraps in the large output keycap.

## Input Capture Experiment

The experiment window exists only in debug builds (`#if DEBUG` in the app menu), so no release user has it. It collects keys, apps and URLs as chips and saves nothing. Against the Mapper it adds one thing: dropping an app or file from Finder onto the capture area. The Mapper has no drop target. Everything else it shows, the Mapper already records or picks. Retiring it removes no shipped capability; decide separately whether the Mapper's output keycap should accept a dropped app or file.

## Start with the actual save path

- [Conflict and save](https://github.com/malpern-labs/KeyPath/blob/550f25d96/Tests/KeyPathTests/MapperConflictAndSaveTests.swift) and MapperMultiTapTests cover editor state, conflict choices and numbered steps. MapperAutosaveVisibilityTests checks declined saves. MapperViewModelAppSpecificTests exercises the app store and generator.
- [MapperSaveIntegrationTests](https://github.com/malpern-labs/KeyPath/blob/550f25d96/Tests/KeyPathTests/Integration/MapperSaveIntegrationTests.swift#L38-L49) writes CustomRule directly with reload skipped. A substring such as “b” can occur in “base” even with a broken mapping. Its notification test accepts any sender. Check the exact input, layer, action, modifier side and resulting output. Count writes and reloads through a fixture-owned callback.
- Reuse the injected coordinator, real bridge and task-local capability override in [MediaKeyCaptureToSaveTests](https://github.com/malpern-labs/KeyPath/blob/550f25d96/Tests/KeyPathTests/UI/MediaKeyCaptureToSaveTests.swift#L16-L74). Invoke MapperViewModel.save through the actual edit path. Inspect stored and generated state, delete only the fixture’s generated file, then bootstrap a fresh manager. Verify runtime adoption separately.

## Minimum acceptance matrix

| Check | Cases | Required evidence |
| --- | --- | --- |
| Draft and selection | Plain F, F → Escape, pack-owned F. Open, change rows, cancel, switch layer, key or scope while recording | Zero writes and dispatches. Late callbacks ignored. Pack ownership and original tap unchanged |
| Hold | Picker and recorder, left and right Control. Remove Hold, undo, reopen | One commit per completed edit. Preserve Escape or restore plain F with no redundant rule. Preserve allowed timing and Shift output or block before writing |
| Other outputs | Held layer, chord, app, system action, URL, script, macro | Check supported choices separately. Simulate invocations with fakes. Rehearsal never dispatches. Unsupported combinations cannot overwrite Tap |
| Multiple taps | Double and Triple, boundary times, clear Double with Triple present, Hold plus Double | Keep numbered steps stable. Reject combinations without lossless round trips. Test ordinary typing and timeout boundaries |
| Scope and failure | Everywhere, app-only replacement, unsupported app addition, write failure, reload refusal, undo | Never broaden scope. Preserve previous bytes after failed write. Distinguish saved but inactive from applied. Keep combined app and keyboard restrictions experimental |
| Signed app | Overlay and standalone entry, small window, long labels, keyboard focus, VoiceOver, cold quit and relaunch | Plain view stays compact. Table appears for additional behavior. Verify the running worker owns the regenerated profile and observes expected press, repeat and release with no stuck keys |

## Run work in parallel

1. **Air** — Finish the focused implementation, then run the state and save tests together in one warm dedicated worktree. Give every test its own UUID directory, defaults suite, stores, notification center, clock, fake launcher and teardown. Use independent randomized parallel tests. Reuse compiled products only for matching inputs. Run the snapshot lane separately after visual changes.
2. **Linux** — Concurrently compare sanitized simulator traces for identical fixture bytes and pinned engine revision, including boundary timings. Check portable scripts and summarize logs. AppKit focus, accessibility, macOS event delivery and signing stay on Macs.
3. **Mini** — Allow normal full CI to run. Assign a single operator to the signed candidate and warm disposable guest. Verify the artifact and guest identity. Check stable worker ownership after reopening. For authorized physical tests require exclusive guest routing, capture focus and all keys released before starting. Record cleanup. Reserve fresh guests for consent, installer and release checks.

Suggested focused command from a dedicated checkout with a verified local test bridge

```sh
build-slot -- env KEYPATH_TEST_FILTER='Mapper.*Tests|MediaKeyCaptureToSaveTests' \
  SWIFT_TEST_ARGS='--parallel' ./Scripts/test-lane.sh appkit-ui
```

[The UI lane](https://github.com/malpern-labs/KeyPath/blob/550f25d96/Scripts/test-lane.sh#L179-L220) includes Mapper.*Tests by default but misses MediaKeyCaptureToSaveTests. The override replaces the default filter. Check expected case names, totals and skips in test_output.appkit-ui.txt. Run the unfiltered UI lane for adjacent UI changes. [PR CI](https://github.com/malpern-labs/KeyPath/blob/550f25d96/.github/workflows/ci.yml#L249-L285) runs the full lane with four test workers, skips event-tap tests and enforces clean summaries. Snapshot opt-in and physical evidence remain separate.

## Measure speed without losing coverage

- Record commit, bridge and toolchain identity, machine, concurrent jobs, slot wait, queue time, cache status, bridge preparation, compile, tests, signed swap, guest readiness and end-to-end elapsed time. Report overlap separately. Compare matched cold and warm runs across several changes, with failures and retries retained.
- **Observed in batch 21** — The Air logged 94 seconds of build and 7 seconds of testing while selecting the production rejection case in an experimental run. [The runner](https://github.com/malpern-labs/KeyPath/blob/550f25d96/Scripts/run-tests-safe.sh#L464-L538) omits SWIFT_TEST_ARGS from separate prebuild, then passes --skip-build to test. For compile-time flags use KEYPATH_TEST_PREBUILD=0 and check the intended case actually ran. Add a runner regression for conditional compilation and zero matching tests. Ordinary Mapper runs need no experimental flag.
- [Batch 20 measurements](keypath-1.5.2-and-1.6.md#batch-20--december-13) support verified local bridge reuse. Compare a combined focused run with separate filters on the same revision. Accept a speed change only when case coverage, isolation, warnings, failure visibility and physical checks hold steady.
