# KeyPath release plan

December 12, 2026 · Proposed milestones · Original assessment [e3e37c45c](https://github.com/malpern-labs/KeyPath/commit/e3e37c45c) · Public [1.5.1](https://github.com/malpern-labs/KeyPath/releases/tag/v1.5.1)

**Goal for 1.5.2** — Preserve ordinary typing and the user's existing shortcuts through import, edits, updates and recovery. Keep the session worker architecture. Defer new engine features.

## First parallel batch · merged

Use the [parallel development workflow](../ITERATION_WORKFLOW.md#parallel-development) for future batches. The pilot started at [76038cd05](https://github.com/malpern-labs/KeyPath/commit/76038cd05). Each row has one owner. The two code changes can land independently.

| Owner | Scope | Acceptance and handoff |
| --- | --- | --- |
| Lead | Plan, independent review, integration, VM and installed app | Check both diffs against the failure examples. Verify each branch separately and record the combined build identity. Keep physical input pending separate authorization. |
| Importer agent | Karabiner conversion, fixtures and import guide | Mix a valid mapping with a macro containing an unsupported output. Reject the incomplete action sequence, retain the valid mapping and explain the skip. Check preview and persisted output. |
| Pack agent | [#468](https://github.com/malpern-labs/KeyPath/issues/468), pack ownership and tests | If a second pack claims an owned collection, refuse before changing state. Verify the first owner remains intact and unrelated packs still install. |

If the owners need a common persistence or trigger change, pause that part and have the lead sequence it. During verification, take the next independent item from the priorities below. Review the pilot's wait time, CI results, defects and rework before expanding concurrency.

[The plan](https://github.com/malpern-labs/KeyPath/pull/1685), [pack ownership](https://github.com/malpern-labs/KeyPath/pull/1686) and [complete output sequences](https://github.com/malpern-labs/KeyPath/pull/1687) merged on December 12. All three passed CI and the merge queue on the first attempt. Eight local runs had zero build-slot wait. Finish review-driven changes before full tests when possible. The simple-modifier follow-up required another four-minute run. No serial baseline was measured.

## Second parallel batch

Start from [b1dba23c3](https://github.com/malpern-labs/KeyPath/commit/b1dba23c3). Keep one owner per worktree and one lead for the lab, merge queue and deployment.

| Owner and branch | Scope and stopping condition |
| --- | --- |
| Importer · `codex/optional-inputs` | Audit optional modifiers, combinations with mandatory modifiers and malformed lists. Cover preview, CLI and generated rules with isolated fixtures. Keep valid siblings. Defer shared trigger representation to the design below. |
| Guidance · `codex/session-guidance` | Check the signed-in worker, Secure Input and layout guidance against the current implementation. Leave the importer guide and strings to the importer owner. Track layout implementation separately from copy. |
| Lead · `codex/trigger-plan` | Document the design and verify mixed imports in the Mini lab. Compare baseline, enabled and relaunched output. Stop on uncertain routing, unexpected output or a second worker. Record virtual and physical evidence separately. |

## 1.5.2 priorities

1. **Protect Karabiner mappings.** [PR #1684](https://github.com/malpern-labs/KeyPath/pull/1684) rejects required input modifiers that would disappear or change sides. In a signed guest, Q → A survived import and relaunch while the rejected Fn-E and Right Command-R triggers left E and R unchanged. [PR #1687](https://github.com/malpern-labs/KeyPath/pull/1687) skips incomplete macros and unrepresentable output combinations. Audit optional modifiers next. Compare preview, CLI result, saved rules and generated configuration.
2. **Complete [#747](https://github.com/malpern-labs/KeyPath/issues/747).** On December 12 the macOS 27.3 guest retained permission and Q → A through the public Sparkle update from 1.5.0 to 1.5.1. Revocation and reapproval, logout with Setup open and automatic login after reboot also passed. Still open are same-boot sign-in with Launch at Login enabled and a physical Air lid test. Verify one worker and Q → A after sign-in. Record Option + 2 on the US layout before lid close and after wake, followed by an unmodified 2. Repeat the update check after 1.5.2 ships.
3. **Correct public guidance.** Align README, site, onboarding and migration instructions with the signed-in session and Secure Input limits. Explain keyboard labels versus macOS input sources ([#377](https://github.com/malpern-labs/KeyPath/issues/377)). Verify the exact permission name on each supported OS version. Check links and screenshots.
4. **Exercise persistence and rollback.** Schedule this after the pack ownership change. In an isolated store, save a rule, preview an overlapping pack, keep the original binding, interrupt the next save or reload, then relaunch. Compare persisted JSON, generated configuration, pack ownership, visible mappings and observed output. A failed operation must leave the last working state recoverable. Repeat install, uninstall and undo in the signed guest. [#468](https://github.com/malpern-labs/KeyPath/issues/468) is closed. Retain its recovered-owner test as a prerequisite.

## Where to verify

| Environment | Evidence to collect |
| --- | --- |
| Local worktree | Parallel isolated converter and CLI tests, then repo checks and the full safe gate before PR. Use build-slot for builds and Swift tests. |
| Mini daily macOS 27 guest | Swap the signed candidate, match archive and executable hashes, capture baseline Q, mapped A and A after relaunch. Verify a rejected trigger still types its original letter. |
| Mini fresh guest | Record first launch, denial, approval, recovery and sign-out. The Mini includes the [console ownership fix](https://github.com/malpern/vm-lab/pull/36) and [shell correction](https://github.com/malpern/vm-lab/pull/38). On December 12 the signed lab baseline passed ownership, writability, signature and executable hash checks on both 27.2.1 (UID 502) and 27.3 (UID 501). The December 12 Sparkle run verified public 1.5.0 and 1.5.1 on 27.3. |
| Wi-Fi ESP32 on Mini | Confirm exclusive fixture ownership, USB routing into the intended test target, focus and all keys up. Capture independent down/up events for bare keys, modifiers, tap/hold, repeat and disconnect. Stop on lost focus or routing uncertainty. Release keys and verify normal typing. Keep virtual and physical results separate. |
| Physical MacBook Air | Verify real lid sleep, wake, Option shortcut, Caps Lock and ordinary typing. VM suspension cannot establish this result. |

Use vm-lab for every guest. Close owned leases, verify cleanup and retain the base fingerprint check. The Mini runs vm-lab f6526d8 with ESP32 firmware build f97c6911cafc. Confirm the physical route before sending input. On December 12, [vm-lab #48](https://github.com/malpern/vm-lab/pull/48) added verified temporary USB routing. Three attachment-only probes passed. Physical keystroke delivery and release still need verification.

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
