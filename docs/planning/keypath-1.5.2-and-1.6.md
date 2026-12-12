# KeyPath release plan

December 12, 2026 · Proposed milestones · Original assessment [e3e37c45c](https://github.com/malpern-labs/KeyPath/commit/e3e37c45c) · Public [1.5.1](https://github.com/malpern-labs/KeyPath/releases/tag/v1.5.1)

**Goal for 1.5.2** — Preserve ordinary typing and the user's existing shortcuts through import, edits, updates and recovery. Keep the session worker architecture. Defer new engine features.

## Progress · December 12, 2026

Update this table in every batch. Link the PRs, record the revision actually tested and separate local tests, CI, installed checks and live input. Keep open items visible until they have evidence.

| Batch | Status and evidence | Remaining work |
| --- | --- | --- |
| 1 · [Workflow](https://github.com/malpern-labs/KeyPath/pull/1685), [pack ownership](https://github.com/malpern-labs/KeyPath/pull/1686), [complete outputs](https://github.com/malpern-labs/KeyPath/pull/1687) | Merged and deployed `b1dba23c3`. Pack and importer branches passed 5,633 and 5,636 tests respectively. CI and queue passed first try. | Interrupted writes covered in batch 3. |
| 2 · [Trigger design](https://github.com/malpern-labs/KeyPath/pull/1688), [guidance](https://github.com/malpern-labs/KeyPath/pull/1689), [optional modifiers](https://github.com/malpern-labs/KeyPath/pull/1690) | Merged and deployed `4be3835a4`. Importer passed 57 focused cases and 5,653 full tests. Preview matched import. The signed candidate kept only Q → A, before and after relaunch. | Absent or empty optional lists still permit extra held modifiers. Check mandatory-only generation. Batch 3 corrects the labels-only claim in #1689. |
| 3 · [Backup disclosure](https://github.com/malpern-labs/KeyPath/pull/1691), [pack recovery](https://github.com/malpern-labs/KeyPath/pull/1692), [keymap guidance](https://github.com/malpern-labs/KeyPath/pull/1693) | Merged through `9e0bbaf0f` from `4be3835a4`. CI and queue passed. Full suites passed 5,641, 5,641 and 5,642 tests respectively. Backup branch `351425cb3` passed 15 focused checks including the collapsed empty state. | Check Gallery Undo and live conflict handling. The sheet below supersedes inline expansion. |
| 3 · [Settings sheets](https://github.com/malpern-labs/KeyPath/pull/1694) | Merged as `9ddf407e8` after CI and queue. Candidate `8d4ff8155` passed 5,642 full tests on the combined code. The focused run covered both settings snapshots and 14 backup checks. | Guest verified opening and cancellation. Confirmed restore and the debug-only Experimental sheet still need live coverage. |

### Settings conventions

Keep toggles and pickers in the row. Use an info button for brief help. For history, diagnostics and other tasks that need space, use `SettingsDetailRow` with a labeled trailing button and a native sheet. Leave the main page in place, provide Done, and confirm destructive actions in the sheet. Keep status visible without expanding the list.

### Verification details

- Mini, macOS 27.3 (26C5056a), signed `8d4ff8155`, verified executable hash. The standard desktop guest showed the latest backup age. View Backups opened a sheet with Restore enabled for a staged paired fixture and disabled for a config-only backup. The alert named the selected version. Escape returned to history without changing the configuration or either rule file. Done returned to Repair/Remove. Logs & Diagnostics and Virtual Keys each opened and returned to General. The worker was offline during setup, so this checks UI only. The separate daily attempt stopped on a stale observer read during consent. Keep that failure distinct from the passing desktop run.

- Mini, macOS 27.2.1 (26B131). Signed `b1dba23c3` and importer candidate `d28c3e3e1` both produced A E R for Q E R in the virtual guest keyboard test after enabling the accepted mapping and after relaunch. Rejected mappings left E and R intact. The physical ESP32 sent Q on the first build and E on the candidate. Independent focused capture recorded one A down/up and one E down/up respectively, without repeat. The lab verified return to host, guest removal and the prepared base. The input source identifier was unavailable. This leaves the held-modifier matrix open.
- Mini, macOS 27.2.1 (26B131), signed `4be3835a4`. The lab verified both hashes. The focused virtual keyboard capture first recorded Q, then A with Q → A enabled. It still recorded A after Vim Navigation install, app and worker relaunch, uninstall, reinstall and final removal. Pack ownership and the generated navigation layer matched all five states. After one Parallels read failed, a second read of the same receipt confirmed A. The lab removed the guest and verified the prepared base. This covers the inverse CLI operations. The Gallery Undo button and a live overlapping binding remain open.
- Recovery branch `b78df3e1c` passed 61 focused tests. A fresh manager recovered all four files after an interrupted save and kept H → F16 through uninstall. Layout branch `a39851c23` passed 30 focused tests including four snapshots and generated Colemak E → F. Follow up on the editor tokenizer treating a single semicolon key as a comment. Compare against Kanata’s double-semicolon syntax with a round-trip test.

### How to run the next batch

Follow the [parallel development workflow](../ITERATION_WORKFLOW.md#parallel-development). Keep one lead and up to two independent implementers. Review changes before full suites when possible. The pilot had zero build-slot wait over eight runs but needed a four-minute local rerun after review. No serial baseline was measured. In batch 2, concurrent signing and testing in one SwiftPM directory interfered with packaging. Sequence those operations per worktree. Run independent worktrees and VM preparation concurrently. Stagger full snapshot suites on the Air. During batch 3, overlapping suites hit the 240-second runner limit even with build slots available. Use a longer local runner deadline for a loaded machine and keep the individual assertions intact. One owner verifies the queue and deploys once from clean master under the [standing authorization](../../AGENTS.md#pr-workflow--git-safety).

## 1.5.2 priorities

1. **Protect Karabiner mappings.** [PR #1684](https://github.com/malpern-labs/KeyPath/pull/1684) rejects required input modifiers that would disappear or change sides. In a signed guest, Q → A survived import and relaunch while the rejected Fn-E and Right Command-R triggers left E and R unchanged. [PR #1687](https://github.com/malpern-labs/KeyPath/pull/1687) skips incomplete macros and unrepresentable output combinations. [PR #1690](https://github.com/malpern-labs/KeyPath/pull/1690) rejects unsupported nonempty optional modifier lists. Compare preview, CLI result, saved rules and generated configuration.
2. **Complete [#747](https://github.com/malpern-labs/KeyPath/issues/747).** On December 12 the macOS 27.3 guest retained permission and Q → A through the public Sparkle update from 1.5.0 to 1.5.1. Revocation and reapproval, logout with Setup open and automatic login after reboot also passed. Still open are same-boot sign-in with Launch at Login enabled and a physical Air lid test. Verify one worker and Q → A after sign-in. Record Option + 2 on the US layout before lid close and after wake, followed by an unmodified 2. Repeat the update check after 1.5.2 ships.
3. **Correct public guidance.** Align README, site, onboarding and migration instructions with the signed-in session and Secure Input limits. Distinguish System and QWERTY from alternative keymaps that generate base rules. Avoid double remapping with macOS input sources ([#377](https://github.com/malpern-labs/KeyPath/issues/377)). Verify the exact permission name on each supported OS version. Check links and screenshots.
4. **Exercise persistence and rollback.** In an isolated store, save a rule, preview an overlapping pack, keep the original binding, interrupt the next save or reload, then relaunch. Compare persisted JSON, generated configuration, pack ownership, visible mappings and observed output. A failed operation must leave the last working state recoverable. Repeat install, uninstall and undo in the signed guest. [#468](https://github.com/malpern-labs/KeyPath/issues/468) is closed. Retain its recovered-owner test as a prerequisite.

## Where to verify

| Environment | Evidence to collect |
| --- | --- |
| Local worktree | Parallel isolated converter and CLI tests, then repo checks and the full safe gate before PR. Use build-slot for builds and Swift tests. |
| Mini daily macOS 27 guest | Swap the signed candidate, match archive and executable hashes, capture baseline Q, mapped A and A after relaunch. Verify a rejected trigger still types its original letter. |
| Mini fresh guest | Record first launch, denial, approval, recovery and sign-out. The Mini includes the [console ownership fix](https://github.com/malpern/vm-lab/pull/36) and [shell correction](https://github.com/malpern/vm-lab/pull/38). On December 12 the signed lab baseline passed ownership, writability, signature and executable hash checks on both 27.2.1 (UID 502) and 27.3 (UID 501). The December 12 Sparkle run verified public 1.5.0 and 1.5.1 on 27.3. |
| Wi-Fi ESP32 on Mini | Confirm exclusive fixture ownership, USB routing into the intended test target, focus and all keys up. Capture independent down/up events for bare keys, modifiers, tap/hold, repeat and disconnect. Stop on lost focus or routing uncertainty. Release keys and verify normal typing. Keep virtual and physical results separate. |
| Physical MacBook Air | Verify real lid sleep, wake, Option shortcut, Caps Lock and ordinary typing. VM suspension cannot establish this result. |

Use vm-lab for every guest. Close owned leases, verify cleanup and retain the base fingerprint check. The Mini runs vm-lab f6526d8 with ESP32 firmware build f97c6911cafc. Confirm the physical route before sending input. On December 12, [vm-lab #48](https://github.com/malpern/vm-lab/pull/48) added verified temporary USB routing. Three attachment-only probes and two single-key physical checks passed. See live evidence above. Check focus after Keyboard Setup Assistant appears. Never replay an uncertain submission.

For each result record the build SHA or public version, artifact hash, OS, input source, keyboard, expected and observed output, recovery state and evidence link. Mark gaps explicitly. Keep private logs out of the public repository.

**Release decision** — Hold for any broadened trigger, lost configuration, stuck key, duplicate worker, or unrecoverable permission/update failure. Resolve or explicitly disposition missing evidence before publishing. Run full project gates and signed candidate checks on the final commit. Keep release publication separate from implementation.

## 1.6 discovery

### Karabiner-Elements importer · structured triggers end to end

A Karabiner rule can mean “only when Command is held, pressing A emits B.” Converting that trigger to a string loses the distinction between the physical key and the matching policy. Putting `M-a` in Kanata’s `defsrc` cannot express that policy. Dropping the prefix would turn ordinary A into B. Keep rejecting unsupported combinations with a precise reason until the runtime can match them.

1. **Represent the trigger explicitly.** Decode physical key or chord, mandatory modifiers, allowed extras (absent, empty, specific set or `any`), left/right constraints and app or device conditions. Keep output modifiers and ordered actions separate. Preserve enough source detail to explain each skip. Never expand a restricted trigger to a bare key.
2. **Use one conversion result.** Have preview, CLI, editor, persistence and conflict detection consume the same typed trigger and action. Compare overlapping modifier sets explicitly. Replace the internal representation directly during internal development. Back up personal configuration before a format change and avoid a general migration framework.
3. **Prove the backend first.** Prototype Command-A and plain A together. Keep physical keys in `defsrc` and evaluate modifier state in the generated behavior or worker. Verify consumption of required modifiers, propagation of allowed extras, key-up order, repeat and release on interruption. If the backend cannot express a combination exactly, skip just that mapping before saving. Check all currently accepted mandatory prefixes against real generated configuration before widening support.
4. **Gate each supported shape on behavior.** Parse the generated configuration with bundled Kanata. Compare preview, saved rules, reloaded configuration and live down/up events before and after relaunch. For a left-Command-only trigger, plain A, right Command-A and disallowed extra modifiers must retain their original behavior. Left Command-A alone must produce the intended output exactly once. Repeat with allowed Shift, `any`, chords, tap-hold and app/device conditions before enabling each. Include a valid sibling in every rejection fixture.

### Other discovery

- Observe a first-time user granting access, creating a remap, discovering a held layer, resolving a conflict and undoing it. Measure time to a working first remap, help requests and wrong turns. Aim for under one minute after permission approval. Prioritize repeated failures.
- Follow [#1646](https://github.com/malpern-labs/KeyPath/issues/1646) and [ADR-048](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-048-opt-in-per-keyboard-rules.md) before enabling per-keyboard actions. Use the ESP32 and a second keyboard for overlapping presses, same-key holds and reconnects. Record missed, wrong and ambiguous matches and latency separately. Require safe fallback on ambiguity and investigate every wrong-device action before proceeding.
- Keep input monitoring opt-in. Revisit engine integration and settings only after reviewing the data. Defer broader Kanata parity and manager consolidation unless a measured user problem calls for them.
