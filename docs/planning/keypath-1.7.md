# KeyPath 1.7 · Release plan

December 26, 2026 · Scope agreed with Micah. This page says what ships and in what order. The linked plans hold the detail and the acceptance checks.

The new Mapper, pack fixes, clearer failure messages and command-line setup are already on `master`. The rest is a few intense days of work in three lanes. On-screen checks and hands-on testing are the limit, not writing code.

## Lanes

One session owns each lane, in its own worktree. Work inside a lane is one PR after another, because those changes share files.

| Lane | Order | Detail |
| --- | --- | --- |
| **Mapper** | 1. **Try It** after adding a behavior. 2. Retire the Input Capture Experiment once recording matches it. | [Mapper](mapper-1.7.md), [test plan](mapper-1.7-testing.md) |
| **Settings** | 1. Leader Key moves to Rules. 2. Repair/Remove becomes Advanced. 3. Reassignable global shortcuts. 4. Script approvals. 5. Retire the broad AI Config Generation controls. | [Settings roadmap](settings-roadmap.md#17--improve-editing-and-guidance) |
| **Overlay** | Measure drawing speed. Done on the Mini: typing was too slow and is fixed. The Air is still to be measured. | [Overlay](overlay-1.7.md) |

Leader Key and Advanced must ship in the same release, so settings move once.

**Moved out on December 26, 2026:** learning tips go to [1.8.4](1.8.4.md), then called 1.9 (Micah's decision). The side panel rebuild goes to 1.8, where the Mapper's first view is replaced anyway, so it is built once.

## Not committed to 1.7

- **Per-keyboard rules** stay research. They need attribution evidence from real keyboards first ([question and tests](keypath-1.5.2-and-1.6.md#17-research--app-and-keyboard-together)).
- **One-handed Home Row Mods** needs a typing trial from Micah. If that goes well early, it can ship off by default ([proposal](home-row-roll-1.7.md)).

## Held back from the public release

**Window Manager Shortcuts** is finished and on Micah's Mac, but stays out of the public 1.7 (Micah's decision,
December 26, 2026) until both are true:

- [x] Turning it on finds shortcut conflicts and helps the person resolve them ([plan](app-shortcuts.md#finding-conflicts-before-the-public-release)). *Built December 27; tested with made-up apps, not yet with a real one running.*
- [ ] Micah has used it with a real window manager for a while.

How the hold works:

- `Sources/KeyPathRulesCore/HeldRules.swift` has the list. Only a Debug build shows a held rule, and
  `quick-deploy.sh` installs a Debug build. `release.sh` and `release-candidate.sh` make Release builds, which leave it
  out. A release candidate installed on Micah's Mac therefore hides it until the next quick deploy.
- A build that leaves the rule out keeps the saved copy in the file, on or off, for the next build that has it.
- The guide and the release note wait in [`docs/held`](../held/README.md), which also says how to end the hold.
  `Scripts/check-held-rules.py` stops a release or guide publication that names a held rule.

## Machines

- **Mini:** CI and signed VM checks.
- **Air:** interface work and hands-on testing.
- **Linux:** portable checks and log analysis.
- **Overlay measurement** needs nothing else building on the Mac being measured. Run it overnight or in a break.

Grade each batch with the [rubric](../ITERATION_WORKFLOW.md#evaluating-a-run), ideally from a session that did not write the code.

## Before release

- [x] No path saves rules after failing to read them. `RuleCollectionStore.loadCollections()` answers an unreadable file with the defaults, and the command-line collection commands and the Karabiner import then save what they got. The app's own rule edits already refuse.
- [x] Mapper tried on a physical keyboard, including Hold, Double Tap and Triple Tap. *December 27, the Mini and the real test keyboard. In the Mapper: D given a Hold of Shift, K a Double Tap of Y and a Triple Tap of X, each saved on its key press. Typed on the keyboard: tap gave `dka`, hold gave `ABc`, double tap `ykk`, triple tap `xka`, all as expected. The installed-app check types the same four on every release, with rules made from the command line.*
- [ ] A short physical-keyboard session after each day of work.
- [ ] Leader Key page tried on a Mac (#1863): click both pictures and change the delay, by keyboard and with VoiceOver, and once with a sequence turned on. *Done on the Mini on December 27 by pointer: both pictures, and Short, Custom and Long, each saved. Every control has a spoken name. With a sequence on, the pictures give way to the note about holding and releasing, and come back when it is off. By keyboard, later the same day with Keyboard navigation turned on for the check: Tab reaches the switch, the key picker, both pictures and the delay, each with a focus ring; Space chooses a picture; on the delay the arrow keys move and Space chooses. The selected picture reports itself as selected. Still to do: VoiceOver itself. It started, but its welcome dialog belongs to a system process the screen tools may not control, so someone has to press V on it once.*
- [x] Every row in Advanced opened and closed again on a Mac (#1863), including the Uninstall prompt without confirming it. *Mini, December 27: all seven.*
- [x] A save from the command line reloads the engine once. *December 27: it reloaded twice, the second time about 3.5 seconds later, because KeyPath took the command line's own write for an edit made by hand. Checked on the Mini: four saves, four reloads.*
- [ ] Reference pictures refreshed for every changed screen. The PR checks do not compare them; add the `pictures` label to [see them](../testing/pictures.md). *December 27, after the Mapper fixes: `Scripts/release-picture-tests.sh` passes all 89 on the Mini. It caught one real fault first, "Press a key…" breaking onto three lines, now fixed. Run it again after any later screen change.*
- [x] The four out-of-date overlay pictures re-recorded on a Mac. They are [listed here](../testing/pictures.md#pictures-that-already-differ), and the release check compares them. *Not needed: on December 27 `Scripts/release-picture-tests.sh` passed all 88 on the Mini, which makes the release. They differ only on GitHub's Mac.*
- [ ] Features frozen before the last day, which is only for signed checks, guides and release notes.
- [x] Guides name the new locations of Leader Key and Advanced. *Checked December 27: the guides already did; the README's Uninstall line was the last.*
- [x] The release command tries the build it has just installed, with real key presses from the test keyboard, and refuses to publish without that. *December 27: `Scripts/release-installed-checks.sh`. An older line is not installed on the release Mac, so there the command asks where it was tried.*
- [ ] Letters lost once while a rule was saved during typing. *Mini, December 27, the real test keyboard: 1 run in 13. The engine received every key and decided each one correctly, but 17 letters in a row never reached the window and one arrived late, starting about half a second after the reload had finished. Not seen again in 12 more runs. Nothing recorded the engine's output that time, so the cause is unknown; a typing failure now keeps every key that arrived and KeyPath's log in `~/Library/Logs/KeyPath/typing-check`.*
