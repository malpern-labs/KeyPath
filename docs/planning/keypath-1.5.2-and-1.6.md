# KeyPath release plan

December 12, 2026 · Proposed milestones · Baseline [e3e37c45c](https://github.com/malpern-labs/KeyPath/commit/e3e37c45c) · Public [1.5.1](https://github.com/malpern-labs/KeyPath/releases/tag/v1.5.1)

**Goal for 1.5.2** — Preserve ordinary typing and the user's existing shortcuts through import, edits, updates and recovery. Keep the session worker architecture. Defer new engine features.

## 1.5.2 work in order

1. **Protect Karabiner triggers.** First patch implemented locally on `codex/karabiner-input-scope`. Skip tap-hold and simultaneous triggers with mandatory modifiers and reject mandatory prefixes that would disappear or change sides. Show the reason and retain valid siblings. Test simple, macro, launcher and consumer-key paths. The 49 focused Karabiner tests passed in parallel. Full release checks remain pending. Follow up by checking optional modifiers, dropped output actions and mixed macros. Compare the preview, CLI result, saved rules and generated config. A rejected mapping must never appear as a bare key.
2. **Verify the public upgrade and recovery.** Record the three outstanding [#747](https://github.com/malpern-labs/KeyPath/issues/747) results separately. Start on public 1.5.0 with a saved Q → A rule. Update via Sparkle to 1.5.1 and verify the grant and actual output survive. On public 1.5.1 revoke and regrant permission, then sign out with Setup open and sign back in with Launch at Login enabled. Verify one owned worker and Q → A after each recovery. On the physical Air, record a specific Option shortcut before lid close and after wake, followed by an unmodified key. Repeat the update check after 1.5.2 ships.
3. **Correct public guidance.** Align README, site, onboarding and migration instructions with the signed-in session and Secure Input limits. Explain keyboard labels versus macOS input sources ([#377](https://github.com/malpern-labs/KeyPath/issues/377)). Verify the exact permission name on each supported OS version. Check links and screenshots.
4. **Exercise persistence and rollback.** In an isolated store, save a rule, preview an overlapping pack, keep the original binding, interrupt the next save or reload, then relaunch. Compare persisted JSON, generated configuration, pack ownership, visible mappings and observed output. A failed operation must leave the last working state recoverable. Repeat install, uninstall and undo in the signed guest. Resolve [#468](https://github.com/malpern-labs/KeyPath/issues/468) before adding another overlapping system pack.

## Where to verify

| Environment | Evidence to collect |
| --- | --- |
| Local worktree | Parallel isolated converter and CLI tests, then repo checks and the full safe gate before PR. Use build-slot for builds and Swift tests. |
| Mini daily macOS 27 guest | Swap the signed candidate, match archive and executable hashes, capture baseline Q, mapped A and A after relaunch. Verify a rejected trigger still types its original letter. |
| Mini fresh guest | Record first launch, denial, approval, recovery and sign-out. The Mini includes the [console ownership fix](https://github.com/malpern/vm-lab/pull/36) and [shell correction](https://github.com/malpern/vm-lab/pull/38). On December 12 the signed lab baseline passed ownership, writability, signature and executable hash checks on both 27.2.1 (UID 502) and 27.3 (UID 501). Repeat with public 1.5.0 before testing Sparkle. |
| Wi-Fi ESP32 on Mini | Confirm exclusive fixture ownership, USB routing into the intended test target, focus and all keys up. Capture independent down/up events for bare keys, modifiers, tap/hold, repeat and disconnect. Stop on lost focus or routing uncertainty. Release keys and verify normal typing. Keep virtual and physical results separate. |
| Physical MacBook Air | Verify real lid sleep, wake, Option shortcut, Caps Lock and ordinary typing. VM suspension cannot establish this result. |

Use vm-lab for every guest. Close owned leases, verify cleanup and retain the base fingerprint check. At planning time the Mini reported lab commit 748492cb and ESP32 firmware f97c6911cafc with Wi-Fi and USB connected. Confirm the physical route before sending input. The installed lab map does not yet qualify macOS 27 USB passthrough.

For each result record the build SHA or public version, artifact hash, OS, input source, keyboard, expected and observed output, recovery state and evidence link. Mark gaps explicitly. Keep private logs out of the public repository.

**Release decision** — Hold for any broadened trigger, lost configuration, stuck key, duplicate worker, or unrecoverable permission/update failure. Resolve or explicitly disposition missing evidence before publishing. Run full project gates and signed candidate checks on the final commit. Keep release publication separate from implementation.

## 1.6 discovery

- Observe a first-time user granting access, creating a remap, discovering a held layer, resolving a conflict and undoing it. Measure time to a working first remap, help requests and wrong turns. Aim for under one minute after permission approval. Prioritize repeated failures.
- Follow [#1646](https://github.com/malpern-labs/KeyPath/issues/1646) and [ADR-048](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-048-opt-in-per-keyboard-rules.md) before enabling per-keyboard actions. Use the ESP32 and a second keyboard for overlapping presses, same-key holds and reconnects. Record missed, wrong and ambiguous matches and latency separately. Require safe fallback on ambiguity and investigate every wrong-device action before proceeding.
- Keep input monitoring opt-in. Revisit engine integration and settings only after reviewing the data. Defer broader Kanata parity and manager consolidation unless a measured user problem calls for them.
