# Keeping one owner for each decision

A new way to ask for an edit is welcome. It must reach the same code that
decides what the edit means. Two functions on the same class can disagree
just as easily as two services.

On the 1.7 freeze, Home Row Arrows owned F. The CLI's `add` command refused
F → Z. Its `ensure` helper saved a second owner. Applying failed, and an
unrelated F14 edit could no longer apply. Both helpers were on
`RulesFacade`. Counting classes would have missed it.

## Before opening a second path

1. **Name the decision in a sentence.** For example, “May this edit replace
   the binding on F in this layer?” Identify the inputs that can change
   the answer, including the saved revision and explicit replacement consent.
2. **Trace two callers.** Follow the nearest working feature from entry point
   through the decision, write, reload and reported result. Search from the
   store or effect back to its callers too. Include less visible paths such
   as import, recovery, reset, a background task or a CLI batch.
3. **Choose where the change belongs.** Extend the current decision once.
   Callers may parse arguments, request consent, present a result or adapt a
   transport. If a caller can pick a different winner, apply a different
   default, write around validation or turn “pending” into success, it has
   acquired policy. Move that choice back to the owner.
4. **Prove reuse.** Add one case that would distinguish the old and new
   behavior. Drive the real entry points with equivalent inputs. A unit test
   of their common helper alone cannot prove either caller actually uses it.

If there is only one caller, test the decision and its observable effect
directly. Pure rendering, translation and other changes that leave decisions
and effects alone need no ownership paperwork.

## Where to start looking

This table identifies the seams in the current system. The linked
contracts describe the details. RuleBook starts as the lookup for custom rules.
The [1.8 plan](../planning/1.8.md) extends it. Do not add a second service beside it.

| Question | Follow this path today | What a new caller must preserve |
|---|---|---|
| Which record is editable and what else claims this key? | For a custom rule, [RuleBook](../../Sources/KeyPathRulesCore/RuleBook.swift) selects the editable record for the Mapper, Reset and the CLI rule commands. Copy, paste and swap in the overlay, collections and packs still select their own. [AdmissionEngine](../../Sources/KeyPathRulesCore/AdmissionEngine.swift) evaluates competing claims. `settleConflicts` in [RuleCollectionsManager](../../Sources/KeyPathAppKit/Services/RuleCollections/RuleCollectionsManager+ConflictResolution.swift) asks about each one and turns the other rule off. | Keep the editable record separate from the list of active owners. Reuse canonical key and layer identity. A chord is unordered. A sequence is ordered. |
| Which rules and layers are there? | Screens read [SavedRules](../../Sources/KeyPathRulesCore/SavedRules.swift), and commands read it or a facade. `rule show` asks the custom-rule store, which uses the shared lookup. The stores' own loads are internal, and loading to change rules needs a permit ([RulesToChange](../../Sources/KeyPathRulesCore/RulesToChange.swift)). | Count custom rules as well as collections, and say whether rules that are off count. |
| Can this change be saved? | Follow the [app save and CLI paths](configuration-save-pipeline.md) under the directory operation permit. [ConfigurationService](../../Sources/KeyPathRulesCore/ConfigurationService.swift) generates configuration and coordinates recoverable writes. For the commands that save rule files themselves, [RuleSetCheck](../../Sources/KeyPathRulesCore/RuleSetCheck.swift) decides. | Check the actual proposal against the loaded revision. A lock serializes cooperating writers. It cannot decide which edit is valid. |
| What is a key called, and which key is it? | [KeyNames](../../Sources/KeyPathRulesCore/KeyNames.swift) holds each key's name in a configuration, its name in the engine's events, its Mac code, its other spellings and its symbol. [KeyDisplayFormatter](../../Sources/KeyPathAppKit/Utilities/KeyDisplayFormatter.swift) writes the labels people see. | Look a key up by any name or by code. [A test](../../Tests/KeyPathTests/Lint/KeyNameListLintTests.swift) refuses a new list of key names or codes; the lists it allows are keys chosen for a purpose, or another app's names, each with its reason. |
| Where are the letters, and which keyboard is shown? | The saved rules decide the letter layout. [RuleCollectionsManager+Keymap](../../Sources/KeyPathAppKit/Services/RuleCollections/RuleCollectionsManager+Keymap.swift) writes it to `KeymapPreferences` once a change is saved, and a picker asks for a change through `setActiveKeymap`. [AutoDetectKeyboardController](../../Sources/KeyPathAppKit/Services/Devices/AutoDetectKeyboardController.swift) changes the keyboard shown, through `selectLayout`. [A test](../../Tests/KeyPathTests/Lint/LayoutChoiceLintTests.swift) refuses any other writer. | A view reads `@SavedLetterLayout` or `@ShownKeyboardLayout` and cannot set them. Nothing shows a layout as chosen before the keys use it, except the mark in its own picker. Connecting a keyboard changes the picture, never the letters. |
| What did the person press, and when does recording end? | `recorder()` in [MapperViewModel+CaptureManagement](../../Sources/KeyPathAppKit/UI/Mapper/MapperViewModel+CaptureManagement.swift) makes the only recorder. `MapperRecording` holds what is being recorded as one value that only that file can change: `begin` starts a recording and ends any other, and `endRecordings` is the only rule for ending one early. In the overlay, `select` is the only way to change which part of a key is edited, and it ends the recording for the old part. `KeyRecorderLintTests` lists every other key listener and why it is not a recorder. |
| Is the keyboard hidden for now, and does it come back? | `hide(for:)` and `restore(after:)` in [LiveKeyboardOverlayController](../../Sources/KeyPathAppKit/UI/Overlay/LiveKeyboardOverlayController.swift) are the only way in. [OverlayHolds](../../Sources/KeyPathAppKit/UI/Overlay/OverlayHolds.swift) holds who is hiding it. | Each window has its own case and gives back only its own hold. A keyboard the person closed stays closed. `TemporaryHidingLintTests` lists every holder. |
| What does the launcher put back when it ends? | `LauncherSession` in [LiveKeyboardOverlayController+LauncherSession](../../Sources/KeyPathAppKit/UI/Overlay/LiveKeyboardOverlayController+LauncherSession.swift). It ends once, with `chose` or `left`. | The layer's message and the chosen action arrive in either order. Turning the keyboard on or off meanwhile wins. A KeyPath window, or something macOS shows over every app, keeps the front: windows say so through `comeForwardForWindow()`. |
| Are packs turned off to make room for another? | [PackSwitch](../../Sources/KeyPathAppKit/UI/Gallery/PackSwitch.swift), which the pack page's window controller makes and keeps past the page. | It finishes or puts them back, once. A question nobody can answer counts as Cancel. Messages go to a window of their own once the page is gone. |
| Is a window still open? | [SingleWindow](../../Sources/KeyPathAppKit/Utilities/SingleWindow.swift), for setup, Help and the pack page. | A window in the Dock is open but not visible. Clean up when that window closes, not when any does. |
| Which change goes first? | [ConfigurationOperationGate](../../Sources/KeyPathCore/ConfigurationOperationGate.swift) runs changes in the order they ask. `send` in [KanataTCPClient+Connection](../../Sources/KeyPathAppKit/Services/Networking/KanataTCPClient+Connection.swift) does the same for the engine: a request keeps the connection until the last line of its answer. | Take a place before reading what the change depends on, and decide inside the operation. Several steps that belong together share one permit. `PrivateLineLintTests` lists every line kept elsewhere and what it checks at its turn. |
| Is a pack installed, active or displaced? | `packsOn` in [InstalledPackTracker](../../Sources/KeyPathRulesCore/InstalledPackTracker.swift) says which packs are on. One exception: the Gallery page of a pack that manages others goes by its record, which holds the settings to put back. At launch the saved rules win over a pack's record, unless the rules file had lost the entry. [PackPlan](../../Sources/KeyPathRulesCore/PackPlan.swift) works out what turning a pack on or off changes and gives back. [PackInstaller](../../Sources/KeyPathAppKit/Services/Packs/PackInstaller.swift) and the [pack transaction](configuration-save-pipeline.md#pack-metadata-ownership) handle record changes. | A tracker record alone cannot prove a binding is active. Views must not repair the record or infer success from cached data. |
| How is a pack turned on or off? | `turnOnPack` and `turnOffPack` in [KanataViewModel](../../Sources/KeyPathAppKit/UI/ViewModels/KanataViewModel.swift) for the Rules list, and the pack page for itself. Both use PackInstaller, which asks through the manager. | Never switch the pack's collection instead when it fails. A person who cancels gets `CancellationError`, which is shown to nobody. With a damaged list of installed packs, PackInstaller can still turn a pack off, and not on. |
| How are all of a person's own rules cleared? | `clearAllCustomRules` in [RuntimeCoordinator+RuleCollections](../../Sources/KeyPathAppKit/Managers/RuntimeCoordinator+RuleCollections.swift). | It clears the rules for every app and for single apps, or neither. Say they are cleared only when it returns true. |
| How does Settings open at a tab? | `openPreferencesTab` in [App](../../Sources/KeyPathAppKit/App.swift). | It notes the tab, then opens the window, so it works while Settings is closed. `SettingsNavigationLintTests` refuses another way. |
| Did a saved change reach the keyboard? | Follow the [reload result](configuration-save-pipeline.md#save-result-boundary) through the app or CLI. | Distinguish saved, applied, pending, rejected and failed. Readiness checks cannot turn a missing acknowledgement into success. |
| May we capture, post, repair or restart? | Use the [existing responsibility map](../../AGENTS.md#responsibility-map) and [repair matrix](../process/installer-repair-state-matrix.md). | Keep permission evidence, lifecycle decisions and per-event safety checks distinct. The worker must still recheck the live session at the point of use. |

A cache may present a snapshot with known freshness. It cannot choose a
winner when the authoritative read fails. An independent check at a trust
boundary can reject stale or unsafe work. It must not invent a fallback action.

## What must land before the next RuleBook change

- Make ownership part of [planning and review](../process/agent-pr-invariants.md).
  Use the same question for a new method, overload, flag, callback or fallback
  as for a new type.
- Turn the existing direct store references into a shrinking list in
  [RuleStoreWriteLintTests](../../Tests/KeyPathTests/Lint/RuleStoreWriteLintTests.swift).
  This test runs with the existing lint tests before push and in CI. It checks
  source path, enclosing type and function, store method and count. A new
  overload cannot inherit a save by reusing a method name. An extra save
  in an existing function or a move to an adjacent helper must fail.
  A retired call must lose its allowance in the same change.
- Write a source check with [LintScanner](../../Tests/KeyPathTests/Lint/LintScanner.swift).
  `assertNone` is the way to say that something is nowhere: it first finds the
  example you plant, and a scan of too few files fails. Where an access level or
  a required argument can refuse the mistake, let the compiler do it instead.
- Demonstrate a failure with a second writer, a move that keeps the total
  unchanged, and a stale allowance. Prove the clean checkout passes again.

The test uses SwiftSyntax to find references to `encodedRules`,
`encodedCollections` and `encodedKeymaps`, the step that turns rules into file contents, and to
the retired `saveRules` and `saveCollections` names in `Sources`, including
unqualified references in a store extension. Capturing a method as a value cannot replace a direct
call. The check reads syntax. It cannot infer the receiver's type, follow
control flow within a method or detect a renamed API, raw file write or
copied predicate. Use the caller comparison for those. Prefer a compiler
access boundary wherever the modules permit it. Keep the test until
removing it leaves the same bypass impossible.

**Protect the replacement on day one.** For example, removing seven
`saveRules` calls proves little if any caller can now invoke an unchecked
`commit`. Make the replacement require the validated plan, or keep the
write private to the transaction. Try to bypass it from a second caller.
If the compiler still permits that bypass, extend the test to catch it in
the same PR. Count the old calls and test the new boundary separately.

The rule, collection and layer commands work this way, except turning a collection on or off and
deleting a collection, or deleting or renaming a layer, which save through the app's RuleCollectionsManager. Each of the others runs through `edit` in
[RulesFacade](../../Sources/KeyPathRulesCore/RulesFacade.swift) or
[CollectionsFacade](../../Sources/KeyPathRulesCore/CollectionsFacade.swift), and only that file can make the
`CheckedEdit` that the store's `commit` accepts. A caller in another file does not compile, and a test
allows one `commit` in each. `commit` refuses if the file changed after it was read.

`edit` can build a `CheckedEdit` only from an `AcceptedRuleSet`, and only `RuleSetCheck.accept` makes
one. It generates the whole configuration (rules, collections, app rules and Leader) and asks the engine, for
dry runs too. Collections are checked as they will load: `RuleCollectionStore.asLoaded` adds the built-in defaults
for both. So a new command is checked without doing anything, and a command's own checks inside `edit` only
give a clearer message. It refuses only a problem that the change adds: with saved rules that are already broken, it
compares against the ones that work. Without the engine library it saves only changes that turn on nothing new.
The commands that save through RuleCollectionsManager need the whole result to be valid, so with two
broken collections, neither can be turned off from the command line until one is fixed another way.

The unchecked `saveRules` and `saveCollections` are gone.

App rules save through `stageAppKeymapChange`, and a pack's record through `commitPackRecord` when no rule changes
with it, both in ConfigurationService. Their stores' own saves, and the function that writes a rule file, are internal
to KeyPathRulesCore, so the app and the command line cannot call them. The test above covers the code inside that
module, and counts every place a store encodes or writes. The app can still build a file's contents itself and write
them with Foundation; the test refuses the usual ways of doing that, not every possible one.

Reset saves through `resetRuleState` in ConfigurationService: the configuration, both rule files and the pack
records change in one recoverable write. It is the way out of a broken setup, so it alone skips validation,
and it renames a file, lock or interrupted save it cannot use instead of stopping. What it replaces is kept: in the
usual backup, or beside the original with `.set-aside-` in its name when damage makes a backup impossible. The Karabiner launcher import
uses the same edit as the launcher drawer.

## How to retire the split

| Order | Change and deletion | Evidence to move on |
|---|---|---|
| 1. Establish the behavior | Keep the occupied F case as a failing regression against the freeze. Exercise preview, refusal, confirmed replacement, Undo and an unrelated follow-up edit. | Both clients identify the same owner. Refusal preserves all files and sends no reload. Confirmed replacement can be undone after reopening. F14 remains usable. |
| 2. Share lookup | Move one family of callers at a time to a pure resolution result. Delete their old selection branches. Keep admission as the source of conflict policy. | Compare the selected ID and all competing owners across Mapper, CLI and each migrated view. Include aliases, layers, disabled rules, packs, app overrides and device scope. |
| 3. Share edits | Use one plan for preview and commit. Move custom-rule commands first, then collection and layer commands, launcher import and reset. Remove each superseded write and its test allowance. | Compare files after reopening, generated configuration, reload requests, outcomes and Undo. Inject a corrupt read, a competing edit, an interrupted write and a rejected reload. Never overwrite a newer edit during recovery. |
| 4. Close the boundary | Restrict store writes to the commit implementation. Retire obsolete public methods, decision caches and pack repair shortcuts. | No direct client saves remain. A new UI or CLI entry point needs only an adapter and a case in the shared tests. Retain separate files unless a demonstrated fault justifies migration. |

RuleBook should own selection and the edit plan. It should ask AdmissionEngine
about conflicts and pass the validated plan to the existing transaction code.
Keep platform-specific output, generation, journaling and the decision to
restart the worker with their current owners. Otherwise RuleBook would become
one more implementation of each.

Each change must leave one live answer for the migrated decision. During a
migration a comparison may compute a second answer in tests, with no second
write, reload or notification. If the answers diverge unexpectedly, stop
that slice and keep the current owner. Revert the caller and owner changes together if migration fails.

A temporary compatibility adapter needs a named caller, the one owner it
delegates to, a test and a specific removal condition in the PR. Remove it
when that caller migrates. If the product really needs a different decision,
document the distinguishing input and expected outcomes in the same change.
Do not expand the legacy list to make a failing check pass.

## Examples to keep in review

- [Simple Modifications](../bugs/simple-modifications-save-ownership.md)
  kept rules in the generated file, and its tests used a stand-in engine. The
  real one refused every change. Removed in 1.8.1. Save a rule, and try the real engine.
- [Pack metadata](../bugs/pack-metadata-write-ownership.md) drifted when a
  view repaired a tracker from stale state. Test a failed record write and a
  concurrent disable through the actual entry point.
- [ADR-043](../adr/adr-043-opportunistic-manager-consolidation.md) still
  applies. Fix the decision touched by the feature. Leave unrelated managers
  and platform adapters in place.
