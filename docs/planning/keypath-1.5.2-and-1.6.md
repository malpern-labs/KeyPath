# KeyPath release plan

December 12, 2026 · Proposed milestones · Original assessment [e3e37c45c](https://github.com/malpern-labs/KeyPath/commit/e3e37c45c) · Public [1.5.1](https://github.com/malpern-labs/KeyPath/releases/tag/v1.5.1)

**Goal for 1.5.2** — Preserve ordinary typing and the user's existing shortcuts through import, edits, updates and recovery. Keep the session worker architecture. Use direct upgrades during internal development. Skip legacy migration code while preserving current user-created rules. Defer new engine features.

## Progress · December 13, 2026

Update this table in every batch. Link the PRs, record the revision actually tested and separate local tests, CI, installed checks and live input. Keep open items visible until they have evidence.

| Batch | Status and evidence | Remaining work |
| --- | --- | --- |
| 1 · [Workflow](https://github.com/malpern-labs/KeyPath/pull/1685), [pack ownership](https://github.com/malpern-labs/KeyPath/pull/1686), [complete outputs](https://github.com/malpern-labs/KeyPath/pull/1687) | Merged and deployed `b1dba23c3`. Pack and importer branches passed 5,633 and 5,636 tests respectively. CI and queue passed first try. | Interrupted writes covered in batch 3. |
| 2 · [Trigger design](https://github.com/malpern-labs/KeyPath/pull/1688), [guidance](https://github.com/malpern-labs/KeyPath/pull/1689), [optional modifiers](https://github.com/malpern-labs/KeyPath/pull/1690) | Merged and deployed `4be3835a4`. Importer passed 57 focused cases and 5,653 full tests. Preview matched import. The signed candidate kept only Q → A, before and after relaunch. | Batch 4 covers absent, empty and mandatory-only lists. Batch 3 corrected the labels-only claim in #1689. |
| 3 · [Backup disclosure](https://github.com/malpern-labs/KeyPath/pull/1691), [pack recovery](https://github.com/malpern-labs/KeyPath/pull/1692), [keymap guidance](https://github.com/malpern-labs/KeyPath/pull/1693) | Merged through `9e0bbaf0f` from `4be3835a4`. CI and queue passed. Full suites passed 5,641, 5,641 and 5,642 tests respectively. Backup branch `351425cb3` passed 15 focused checks including the collapsed empty state. | Check Gallery Undo and live conflict handling. |
| 3 · [Settings sheets](https://github.com/malpern-labs/KeyPath/pull/1694) | Merged as `9ddf407e8` after CI and queue. Candidate `8d4ff8155` passed 5,642 full tests on the combined code. The focused run covered both settings snapshots and 14 backup checks. | Guest verified opening and cancellation. Batch 4 covers confirmed restore. The debug-only Experimental sheet still needs live coverage. |
| 4 · [Import safety](https://github.com/malpern-labs/KeyPath/pull/1696), [semicolon keys](https://github.com/malpern-labs/KeyPath/pull/1697) | Importer `e980729c` passed 56 focused and 5,633 full tests. Kanata rejected all six prefixed source examples and accepted the supported sibling. Tokenizer `7430b7e1` passed 90 focused and 5,640 full tests after a review fix for mixed block and line comments. | Bare virtual keys passed on the deployed build. Held modifiers and physical sleep remain separate. |
| 5 · [Permission guidance](https://github.com/malpern-labs/KeyPath/pull/1699), [test arguments](https://github.com/malpern-labs/KeyPath/pull/1700), [Gallery Undo](https://github.com/malpern-labs/KeyPath/pull/1701) | Checked 65 local references and 13 window actions. Full gates passed for runner `c93fb296` and Gallery `39a2224b`. Gallery completed all 27 focused parallel cases. On the signed batch 4 build, conflict cancellation and live restore passed. Rapid toggling reproduced a stale Undo banner. | Verified on signed master below. Separately disabled rules are outside pack Undo. Guides still need publication review. |
| 6 · [Function guide](https://github.com/malpern-labs/KeyPath/pull/1703), [CI isolation](https://github.com/malpern-labs/KeyPath/pull/1704), [screenshots](https://github.com/malpern-labs/KeyPath/pull/1705) | Merged through `4e6500a9f`. Checked 20 bindings against 1.5.1 and master. Reproduced six broken screenshot references with Jekyll. Five fixed here, one already fixed on master. Offline help stayed byte-identical. | Review the public permission copy before publishing. Physical lid test passed in batch 7. |
| 7 · Setup and verification | Setup and lab preflight merged. Physical lid check passed on `c40da15c3`. | Public guidance review continues below. |
| 8 · Window Snapping, import, Help and CI | Four PRs merged. Signed `cdaf4924d` installed on the Air and checked on the Mini. | Finish release checks and versioned Help review. |
| 9 · [Guides and draft notes](https://github.com/malpern-labs/KeyPath/pull/1719) | Staged 1.5.2 build 16 for internal verification. | Keep distribution on hold. |

### Batch 9 · December 13

- **Candidate.** The isolated Developer ID build `c00d6b26` adds only the two version fields to `2a1bca75`. Strict signature verification passed. Archive SHA-256 `a0db56552d674c21716751c15f42afe378c51637898dd0231c39c8ac9ada5189`. Executable SHA-256 `9baab10026a5f715abbd5f14d0875cd828022d60f247d59631b9f84e063c1588`. Keep master at 1.5.1 build 15 until release preparation. No migration, notarization, tag, appcast or site publication.
- **Help.** Corrected General, Caps Lock, Karabiner import and opposite-hand shortcuts. Jekyll rendered six changed pages. Checked 60 internal links and 19 image references, including three extensionless links to the Docs index. All 107 hashes for 45 guides and their assets matched both local copies. The signed app contains the same Help bundle as the staged 1.5.2 feed at revision `91aebf3d4d90`. Only 1.5.2 was staged.
- **Home Row Mods.** All eight candidate simulator checks passed with minimal hand-written US fixtures after a 300 ms pause. With key events at 0, 50, 100 and 125 ms and a 150 ms decision window, J + C and J + V produced ⌘C and ⌘V in both On Press and On Release. F + C and A + Tab produced unmodified keys. Every down had a matching up. Generated pack tests and physical typing trials remain 1.6 work.
- **Test results.** The guides branch recorded 5,653 passes. The candidate recorded 5,665 passes and 15 XCTest skips. Its 12 additional passes were PackRuntimeBehaviorTests using the locally built simulator. Three stale cache and feed cases passed. Four LayerKeyMapperCollectionTests still look for the old Resources/kanata_simulator path. A temporary worktree link to the signed candidate simulator enabled a parallel rerun with four cases and zero failures or errors in xUnit. Removed the link. The remaining 11 skips cover opt-in device, Keychain and physical keyboard tests, a retired daemon, preview output and an older bridge fixture. Follow up by using the CI simulator override and unique temporary paths for the four collection tests.
- **Shipping preflight.** A person must confirm the selected Xcode 27.2 build 27B52 before distribution. Verify the installed worker with the Air unlocked. Without create-dmg, packaging falls back to a plain disk image.

### Batch 8 · December 13

- **Window Snapping.** [#1712](https://github.com/malpern-labs/KeyPath/pull/1712) shipped internally at `a1db2d87a`. In a macOS 27.3 guest the permission banner pushed the bottom of More shortcuts outside the 760 × 640 window. [#1715](https://github.com/malpern-labs/KeyPath/pull/1715) merged as `cb26a595` and moves the button beside the preview in Rules and the gallery. On the Mini’s macOS 27.3 guest `cbx_3191ce3464b3`, Rules showed the warning, the whole button and all eight tiles without scrolling. The popover showed display, Space and undo shortcuts. The switch stayed off. The gallery shares the view and was not separately exercised.
- **Import safety.** Code review found that Setup and Rules could replace an entire saved app keymap during Karabiner import. [#1716](https://github.com/malpern-labs/KeyPath/pull/1716) merged as `9117bba4` and stages the selected apps before writing any imported collections. Three isolated tests cover preservation, repeated import and rejection of conflicts without partial app writes. Both import screens show errors. Collection and launcher saves are separate transactions. A later failure can leave earlier saves committed.
- **Test reporting.** Distinguish parallel XCTest progress from pass records. In the WindowSnap run, 13 XCTest entries and 11 Swift Testing cases produced a misleading count of 12. [#1717](https://github.com/malpern-labs/KeyPath/pull/1717) at `ac052e89` excludes aggregate summaries and misleading suite labels from success counts. The 14 isolated checks passed. Earlier batch totals reflect the previous parser and may include summaries.
- **Offline Help.** [#1714](https://github.com/malpern-labs/KeyPath/pull/1714) merged as `36a4cbcd` and uses exact app versions with no migration. The Mini passed the full suite on `9edba898` and built a 45-guide Help probe. Feed generation checks passed for 1.5.1, 1.5.2 and 1.5.2-beta.1. At the start of this batch, both 1.5 clients accepted the shared `offline-help/1.5` feed. Published revision `3cb6b054` passed all 108 hashes. The build from `144d6066` produced 107 files at `00699c7d`. Each contained 45 articles with working internal links. Eighteen articles and one screenshot differed. An older feed can override new bundled guidance, and publishing the new feed as is would send incompatible instructions to 1.5.1.
- **Internal deployment.** Installed one Developer ID signed build of `cdaf4924d` on the Air. Signature and configuration checks passed. The version remains 1.5.1. The locked session reported Secure Input with the worker stopped. The UI guest matched executable SHA-256 `846d3e7ac9d38f11603b61e6cdcd189887cf1128cf6383e899a94ca497b598c1`.
- **Lab.** Fresh guest `cbx_4639ecf4affe` stopped before consent with `launch-handle-unverified`. Both guests were destroyed with cleanup result 0. Base verification passed with no leaked VMs or staging copies. The failed stage took 18 seconds, less than the 25-second launch timeout. Record callback timing, error code and process handle validity in the next lab investigation. Keep uncertain launches ineligible for automatic replay.
- **Daily guest.** On `cbx_a773d0891ddb`, pre-consent and approval passed on baseline `45f09b163`. Swapping to `cdaf4924d` verified both hashes. The app and a single unprivileged worker kept their PIDs across 15 seconds. Independent virtual keyboard capture recorded Q → Q, then Q → A after applying the rule and Q → A after relaunch. Parallels interrupted the harness during focus verification. The last capture ran separately after rechecking both new PIDs, the lease, console, focus and Secure Input. This verifies remapping after the swap. Fresh consent on the candidate remains open. Cleanup returned 0. The lab reported 15 passes, two warnings (checkout lag and historical cleanup records), no failures and no remaining leases.
- **Verification.** All four branches passed full snapshot runs. The corrected parser counted 5,647 explicit passes for the layout and runner branches and 5,650 each for import and Help. These counts overlap across branches.
- **Build scheduling.** The first Air gate timed out after 240 seconds with three builds active. Two performance tests took 68 seconds together under contention and 19–22 seconds with two jobs. Prefer two heavy Air jobs and send independent checks to the Mini. The two Mini jobs reached 4,673 and 4,651 of 4,814 entries before the 300-second cutoff. The runner change allows 480 seconds for self-hosted CI. The final queue test job passed in 317 seconds including setup. The four workers, crash handling, installer checks and 600-second hosted deadline remain unchanged. Actionlint showed the same diagnostics as the base workflow. Merge queue test jobs waited 6m55s for Help, 8m15s for import, 17s for layout and 18s for the runner fix. Keep two PRs feeding the runners and prioritize queue checks before starting more heavy jobs.
- **Publication hold.** Generate the public Help feed from the version-bumped release tree. Verify that a stale manifest cannot replace bundled content before changing the public pointer. Preserve immutable revisions and 76 site-only assets. Checked all 17 Help PNG references across installation, concepts, Home Row Mods, use cases and Vim navigation against tracked files and PNG signatures. The current installation and privacy guides cover both pane names. Setup uses “Open System Settings” and “Restart KeyPath”. The Window Snapping guide correctly describes a single shared grant. Recheck the rendered release site before publishing. Keep the post-release Sparkle check open.

### Batch 7 · December 13

- **Physical lid check passed on signed `c40da15c3`.** On the US layout, Micah observed ™ from Option–2 before closing the Air and ™ followed by 2 after reopening it. macOS recorded clamshell sleep at 08:08:58 Pacific and lid wake 21 seconds later. The app PID stayed 51562. The worker changed from 52003 to 58881 and reported running on the base layer. This confirms the shortcut and modifier release on this internal build.
- **Setup.** [#1710](https://github.com/malpern-labs/KeyPath/pull/1710) waits for fresh permission evidence before moving on and keeps restart guidance during an inconclusive refresh. The Air slept during discovery. The Mini passed 5,655 tests with snapshots on the same Git tree, including five new regression tests.
- **Development loop.** [#1709](https://github.com/malpern-labs/KeyPath/pull/1709) adds a preflight to the fresh guest instructions. Check the Mini’s registered repository, clean build receipt, ZIP hash and branch tip before admission. Bash and zsh each passed ten isolated source checks and eight simulated admissions. The focused Swift run enumerated 36 cases but reported zero passes. Track parallel XCTest progress separately from explicit pass records and preserve the crash checks.
- **Public guidance.** Hold bulk publication. Against the 1.5.1 site at `f4d82e47`, the review found 23 Markdown differences and one shared screenshot. Review permission labels, the window management second-grant claim, six screenshot links and the lab tools caption. Hold new settings labels, the keymap image and stricter importer guarantees for their matching release. Compare the shared `offline-help/1.5` manifest separately and preserve 76 site-only assets.
- **Signed build.** Both PRs merged through `1278105c3`. The Air passed Developer ID signature verification, configuration validation and the runtime readiness check. The ZIP SHA-256 is `63f50047998285726255e6b6882bc249db832bb9b5143037bff218fb58fbc99c`. Executable SHA-256 is `887fa132a5e3a02ca070ae9013dc7a69ee2527c415b808b0e40c881f86954edb`.
- **Fresh macOS 27 guest passed.** The new preflight fetched the exact revision before admission. On `cbx_6a8dc59496a6`, normal consent passed and the runtime verified in 1.78 seconds without manual relaunch. Samples 15 seconds apart showed the same app and single UID 502 worker with no repeated Accessibility/Summary transitions. Virtual Q yielded q, then a after remapping, then a after reopening. Cleanup returned 0, the base verified, and no VM or staged copy remained. The lab still warns about a stale shared checkout and historical nonzero cleanups. This run exercised virtual input only.
- **Settings and catalog.** The audit found more disclosures in Window Snapping, timing and Home Row controls, dependent rules, KindaVim, Vallack and skipped imports. Use a named button for the shortcut reference and skipped rules, inline controls for simple values, anchored help for explanations and sheets for larger tasks. Keep keystroke sequences readable.

### Batch 6 follow-up · First-run issue

- [Function key settings](https://github.com/malpern-labs/KeyPath/pull/1706) and [the evidence update](https://github.com/malpern-labs/KeyPath/pull/1707) merged. The Air received a single signed internal deployment of `c40da15c3`. Signature and configuration checks passed. The worker was running when the Air was unlocked.
- Guest `cbx_dffe99ed8a03` used archive SHA-256 `8d563b64c8eab1bcdadeb18b57a374471fa52806f998feea66e918c16dcc92dc` and executable SHA-256 `87ff44a4c90a91600ba8a96fc562fa697f15bc81cafe34e923d25376ef0e50ab`.
- **First-run Setup needs a fix.** The matching macOS 27.2.1 guest completed permission consent but timed out waiting for the worker. Setup repeatedly switched between Accessibility and Summary. A manual relaunch restored one worker and a ready status. The first affected revision is unknown.
- **Remapping remains unverified on this build.** Only baseline Q was captured before the transport failed and the lease expired. The lab confirmed cleanup succeeded and the base still verifies. Batch 7 repeated these checks on the fix.
- **Development loop.** The nine isolated portable checks ran in 1.04 seconds on #1704 and 0.62 seconds on #1706. Keep two CI runners. Check the Mini has the candidate commit before admission and let the Mini finish verification and cleanup independently of the Air’s connection. Measure Rust rebuilds before changing caches.

### Batch 6 verification · December 12

- **Same-boot sign-in passed.** A fresh Mini guest on macOS 27.2.1 (26B131) used the signed `6b08b0af3` archive and executable hashes below. With the US input source, the virtual keyboard produced Q before adding Q → A, then A after applying the rule and after reopening the app. The scoped UI helper refused observation. Keyboard navigation in the disposable account enabled Launch at Login. The KeyPath status view and macOS login item registration both confirmed it.
- **Session transition.** Normal logout with Setup open returned to the login window and removed the previous app and worker. The lab verified the public account prompt before submitting its fixture once. The boot UUID stayed unchanged. Finder and Dock returned. Before invoking the CLI, the process list showed a new KeyPath app and one unprivileged worker owned by that app. Doctor reported ready. The existing mapping still produced A without manual app launch or rule creation. Cleanup returned 0, base verification passed and no VM or staged copy remained.
- **Public site.** Keep the new permission labels and screenshots tied to the build they describe. The live site still needs publication review for the old Accessibility instructions and second-grant claim. A guide publish also copies shared pages and help assets. Review the entire staged diff before any public push.

### Batch 5 verification · December 12

All four PRs, including [the plan](https://github.com/malpern-labs/KeyPath/pull/1702), merged through [6b08b0af3](https://github.com/malpern-labs/KeyPath/commit/6b08b0af3e1b92fae8b804d703d6b04a110ae31e). One Developer ID signed internal deployment passed signature and configuration checks. The Air reported Secure Input and stopped the worker. Live evidence comes from the Mini.

- **Daily guest.** Signed archive SHA-256 `0fed16d5379ec4c5d02e63f71c85f5a82c830ecc7dfdc55b413428d1e9c0fe3c` and executable SHA-256 `4498ffeb19826243a873ad3ee1834085c070b5366c007b51726b5769daddee41` matched. Virtual Q produced Q before adding Q → A, then A before and after relaunch. A Parallels error interrupted the first run after the rule was applied. The resumed check retained that rule and verified both remaining captures.
- **Physical input.** Keyboard Setup Assistant took focus after USB attachment. The guard stopped before sending input. After refocusing the dedicated capture app and verifying exclusive routing, Q, Shift-Q and Shift-E produced A, Shift-A and Shift-E with matching key-up and Shift release events. The board returned to the host. This exercised an explicit Q → A rule. Mandatory Karabiner triggers still need the 1.6 design.
- **Standard desktop guest.** Rapid Vim Navigation On → Off showed the correct Off message. Undo restored On. After relaunch one worker was ready, generated configuration matched byte for byte and saved rules matched after sorting enabled key sets. The permission helper timed out observing System Settings. Independent app readiness and persistence checks passed.
- **Cleanup.** Both leases reported complete with result 0. Base verification passed and there were no orphan VMs, staging copies or active daily guest. Lab diagnostics retained two warnings.

### Settings conventions

Apply these conventions across Settings and the entire catalog, including pack details and dialogs. Avoid disclosure triangles and right-chevron rows. Keep toggles and pickers in the row. Use an info button for brief help. For history, diagnostics and other tasks that need space, use `SettingsDetailRow` with a labeled trailing button and a native sheet. Leave the main page in place, provide Done, and confirm destructive actions in the sheet. Keep status visible without expanding the list.

### Verification details

- [Batch 4 plan](https://github.com/malpern-labs/KeyPath/pull/1698) and code merged. Installed Developer ID build `b7c3e827d`, archive SHA-256 `86917b9841bf46ec9fa321f2c7b963ff293c2c78c7d70a1d014babdce6a01439`, executable SHA-256 `da44898207333c7776dd5c8c6ca99dce3faf62146967c336d5cb2cce4fd4d983`. On Mini macOS 27.2.1 (26B131), preview and import skipped five restricted triggers. A separate virtual keyboard capture recorded Q E R T Y U before import and A E R T Y U after enabling and again after relaunch. The input source ID was unavailable. Transport failures interrupted baseline reads. Delivery records were checked before continuing.
- On Mini macOS 27.3 (26C5056a), same archive, Setup showed System & App Protection Override. The grant observer timed out, but the app reported ready with one worker and live remapping worked. Installing Home Row Mods identified the existing D → X rule. Deselecting its disable option blocked Install. Cancel left custom rules and generated configuration byte-identical. A staged paired backup preserved D → X. Virtual Q and D produced Q X, then A X after adding Q → A, then Q X after Restore and again after relaunch with a new worker. The first quit attempt with history open left the app running. Closing the sheet allowed relaunch. Rapidly enabling and disabling Vim Navigation showed Off with a stale “turned on” banner. Guest cleanup and the prepared base fingerprint passed.

- Mini, macOS 27.3 (26C5056a), signed `ed9699244` from [#1695](https://github.com/malpern-labs/KeyPath/pull/1695), executable SHA-256 `23cdca34f95ffc7766c0782fe6c45e889d5198b2a12ddc9a6ad3b7071e7b688f`. During Setup we staged a paired Q → A backup and added E → R. Confirming Restore removed E → R. The automatic safety backup matched all three pre-restore files and restoring it brought both rules back. In each direction the CLI agreed, configuration and custom rules matched byte for byte and collections differed only in enabled-key ordering. Cleanup completed. The offline worker prevented reload, so live input after restore remains open.

- English privacy resources for `ACCESSIBILITY` differ even within macOS 27.3. Build 26C5035r says “Device Control and Data Access” and 26C5056a says “System & App Protection Override”. Verify the visible pane against Setup. Review privacy and window management guides for fixed names or a second grant. Compare the published site with master before publishing documentation.

- Mini, macOS 27.3 (26C5056a), signed `8d4ff8155`, verified executable hash. The standard desktop guest showed the latest backup age. View Backups opened a sheet with Restore enabled for a staged paired fixture and disabled for a config-only backup. The alert named the selected version. Escape returned to history without changing the configuration or either rule file. Done returned to Repair/Remove. Logs & Diagnostics and Virtual Keys each opened and returned to General. The worker was offline during setup, so this checks UI only. The separate daily attempt stopped on a stale observer read during consent. Keep that failure distinct from the passing desktop run.

- Mini, macOS 27.2.1 (26B131). Signed `b1dba23c3` and importer candidate `d28c3e3e1` both produced A E R for Q E R in the virtual guest keyboard test after enabling the accepted mapping and after relaunch. Rejected mappings left E and R intact. The physical ESP32 sent Q on the first build and E on the candidate. Independent focused capture recorded one A down/up and one E down/up respectively, without repeat. The lab verified return to host, guest removal and the prepared base. The input source identifier was unavailable. This leaves the held-modifier matrix open.
- Mini, macOS 27.2.1 (26B131), signed `4be3835a4`. The lab verified both hashes. The focused virtual keyboard capture first recorded Q, then A with Q → A enabled. It still recorded A after Vim Navigation install, app and worker relaunch, uninstall, reinstall and final removal. Pack ownership and the generated navigation layer matched all five states. After one Parallels read failed, a second read of the same receipt confirmed A. The lab removed the guest and verified the prepared base. This covers the inverse CLI operations. Batch 5 covers the Gallery button and conflict cancellation.
- Recovery branch `b78df3e1c` passed 61 focused tests. A fresh manager recovered all four files after an interrupted save and kept H → F16 through uninstall. Layout branch `a39851c23` passed 30 focused tests including four snapshots and generated Colemak E → F. Batch 4 covers the single semicolon key and double-semicolon comments.

### Development loop review

Assign a separate read-only reviewer alongside the two implementers. The lead owns integration and the lab. At implementation, CI and signed verification milestones, record outcomes, overhead, changes made and deferred improvements. Keep decisions about checks with the lead.

- **Applied in batch 5.** Reject ignored positional test flags before compilation. Verify emitted parallel arguments. Give each Mini runner one full job. Fetch missing commits and verify the exact object without switching the Mini checkout. Check lease readiness before installation. Retry only known transient reads with a bound. Reconcile uncertain actions against independent evidence before proceeding. Run short Undo interactions entirely in the guest.
- **Measurement correction.** The old runner counted eight extra summary lines in each batch 4 log. The revised table uses individual XCTest passes plus Swift Testing target totals. Earlier batches retain historical runner reports. In batch 5, Gallery had 4,781 XCTest passes and the runner branch had 4,779. Both reported 860 Swift Testing tests and 27 XCTest skips each. Parallel progress alone can print zero parsed passes. Separate progress from pass counts in a reporting follow-up without weakening crash handling.
- **Next experiment.** Four warm CI jobs spent 195 runner-seconds compiling the Rust host bridge. Compare cold and warm jobs on the same commit before adopting a per-runner cache. Include sorted source inputs, header, build script, SDK and toolchain in the key. Verify the header and load the library before reuse. Preserve the full tests and queue.

### Development loop follow-up

- **Fixed.** [The queue failure](https://github.com/malpern-labs/KeyPath/actions/runs/49020824774) exposed a real clock and shared permissions in startup tests. Three cases now use local clocks and granted fixtures. All 36 focused tests, five Python checks, full local suite and review passed. The [PR](https://github.com/malpern-labs/KeyPath/actions/runs/49022456317) and [queue](https://github.com/malpern-labs/KeyPath/actions/runs/49022483489) passed without extending deadlines.
- **Keep two runners.** The revised CI test phases used 285 and 264 of 300 seconds. Measure runner wait separately from execution. Gallery waited six minutes before its job started.
- **Batch 6 isolation.** PR #1704 moved the shared force-unwrap lint report to RUNNER_TEMP. Nine isolated Python tests run in quality-full in shuffled order, with a logged seed and up to three subprocesses. Tested on Python 3.9, 3.14 and 3.15 including failures and timeouts. The PR check completed all nine tests in 1.04 seconds. Both PR and queue passed. Review dependencies before enabling broader discovery. Check guide coverage parity before skipping any Swift jobs.
- **Measure lab delays.** Preparing the daily guest during CI overlapped 162 seconds of cloning, 156 seconds of keyboard calibration and 184 seconds of consent with other work. Measure calibration retries. Investigate the standard desktop helper’s repeated observation timeout and retain the independent readiness check. Ensure the capture app regains focus after USB attachment before any input.

### How to run the next batch

Follow the [parallel development workflow](../ITERATION_WORKFLOW.md#parallel-development). Keep one lead and up to two independent implementers. Review changes before full suites when possible. The pilot had zero build-slot wait over eight runs but needed a four-minute local rerun after review. No serial baseline was measured. In batch 2, concurrent signing and testing in one SwiftPM directory interfered with packaging. Sequence those operations per worktree. Run independent worktrees and VM preparation concurrently. Stagger full snapshot suites on the Air. During batch 3, overlapping suites hit the 240-second runner limit even with build slots available. Use a longer local runner deadline for a loaded machine and keep the individual assertions intact. One owner verifies the queue and deploys once from clean master under the [standing authorization](../../AGENTS.md#pr-workflow--git-safety).

## 1.5.2 priorities

1. **Protect Karabiner mappings.** [PR #1684](https://github.com/malpern-labs/KeyPath/pull/1684) rejects required input modifiers that would disappear or change sides. In a signed guest, Q → A survived import and relaunch while the rejected Fn-E and Right Command-R triggers left E and R unchanged. [PR #1687](https://github.com/malpern-labs/KeyPath/pull/1687) skips incomplete macros and unrepresentable output combinations. [PR #1690](https://github.com/malpern-labs/KeyPath/pull/1690) rejects unsupported nonempty optional modifier lists. Batch 4 limits complex triggers to no mandatory modifiers and an explicit optional list of `["any"]`. Simple substitutions still work. Skip launcher commands that would change the gesture. An all-skipped import must leave a named collection intact. Compare preview, CLI result, saved rules and generated configuration.
2. **Complete [#747](https://github.com/malpern-labs/KeyPath/issues/747).** On December 12 the macOS 27.3 guest retained permission and Q → A through the public Sparkle update from 1.5.0 to 1.5.1. Revocation and reapproval, logout with Setup open and automatic login after reboot also passed. Same-boot sign-in passed in batch 6 on a separate 27.2.1 guest. The 27.3 upgrade guest did not exercise that transition. The physical Option–2 check passed on the Air in batch 7. Repeat the update check after 1.5.2 ships.
3. **Correct public guidance.** Align README, site, onboarding and migration instructions with the signed-in session and Secure Input limits. Distinguish System and QWERTY from alternative keymaps that generate base rules. Avoid double remapping with macOS input sources ([#377](https://github.com/malpern-labs/KeyPath/issues/377)). Verify the exact permission name on each supported OS version. Check links and screenshots.
4. **Exercise persistence and rollback.** In an isolated store, save a rule, preview an overlapping pack, keep the original binding, interrupt the next save or reload, then relaunch. Compare persisted JSON, generated configuration, pack ownership, visible mappings and observed output. A failed operation must leave the last working state recoverable. Repeat install, uninstall and undo in the signed guest. [#468](https://github.com/malpern-labs/KeyPath/issues/468) is closed. Retain its recovered-owner test as a prerequisite.

### Remaining batches

- **Public release.** On explicit approval, check the final release tree against the candidate, prepare the versioned changelog and run the release gates. Verify the notarized artifact and the rendered site before publication. Check Sparkle from 1.5.1 after publication.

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

**Planning checkpoint · December 13.** The trigger model, acceptance examples and two failed simulator approaches are documented. Four decisions remain before implementation planning is complete.

1. Prove physical source matching and balanced modifier release, or scope the smallest session worker change that could provide them.
2. Select the initial supported modifier combinations and turn each case into an independently testable implementation step. Keep unsupported shapes out of the first release.
3. Rank onboarding improvements and per-keyboard work against observed friction and two-keyboard evidence. Record deferred items and assign separate owners for conversion, runtime and UI once the shared contract is stable.
4. Decide whether to change the default for new Home Row Mods setups after comparing accidental shortcuts, missed shortcuts and delay in typing trials. The [Home Row Mods roadmap](#home-row-mods-roadmap) covers 1.6 and later work.

### Karabiner-Elements importer · structured triggers end to end

A Karabiner rule can mean “only when Command is held, pressing A emits B.” Converting that trigger to a string loses the distinction between the physical key and the matching policy. Putting `M-a` in Kanata’s `defsrc` cannot express that policy. Dropping the prefix would turn ordinary A into B. Keep rejecting unsupported combinations with a precise reason until the runtime can match them.

1. **Represent the trigger explicitly.** Decode physical key or chord, mandatory modifiers, allowed extras (absent, empty, specific set or `any`), left/right constraints and app or device conditions. Keep output modifiers and ordered actions separate. Preserve enough source detail to explain each skip. Never expand a restricted trigger to a bare key.
2. **Use one conversion result.** Have preview, CLI, editor, persistence and conflict detection consume the same typed trigger and action. Compare overlapping modifier sets explicitly. Replace the internal representation directly during internal development. Back up personal configuration before a format change and avoid a general migration framework.
3. **Prove the backend first.** Prototype Command-A and plain A together. Keep physical keys in `defsrc` and evaluate modifier state in the generated behavior or worker. Verify consumption of required modifiers, propagation of allowed extras, key-up order, repeat and release on interruption. If the backend cannot express a combination exactly, skip just that mapping before saving. Batch 4 demonstrated that all six tested modifier prefixes fail in physical source positions.
4. **Gate each supported shape on behavior.** Parse the generated configuration with bundled Kanata. Compare preview, saved rules, reloaded configuration and live down/up events before and after relaunch. For a left-Command-only trigger, plain A, right Command-A and disallowed extra modifiers must retain their original behavior. Left Command-A alone must produce the intended output exactly once. Repeat with allowed Shift, `any`, chords, tap-hold and app/device conditions before enabling each. Include a valid sibling in every rejection fixture.

#### First experiment and acceptance tests

Start 1.6 discovery during 1.5.2 verification. Keep engine changes off the patch branch. One agent can write reference cases against [Karabiner’s modifier rules](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/from/modifiers/) while another compares backend traces. The integration owner checks both before work begins on persistence or editing.

**Proposed first 1.6 experiment.** Start with a single physical letter, mandatory left Command, absent or empty optional modifiers, no conditions and a single unmodified letter output. This separates suppressing and restoring Command from passing through Shift. Map left Command-A to B and independently map Q to A. These are proposed acceptance tests. Record the physical input and output down/up traces before enabling import.

| Input sequence | Required behavior |
| --- | --- |
| Hold Shift and left Command, press A, release Shift before A | Keep the original shortcut. Releasing Shift must not activate B. |
| Press A before left Command | Keep A until release. A fresh A press with Command still held produces B. |
| Release left Command before A, then tap Q | Balance B down and up. Leave Command released. Q produces plain A. |
| Hold left Command, tap A twice, then tap Q | Produce B twice, then Command-A. The generated A must not trigger B. |

At import time, try an unrestricted A mapping alongside the exact left Command-A mapping in both orders. Reject overlapping triggers before writing. Accept provably disjoint triggers in either order.

**Next experiment.** Allow either Shift on the left Command-A trigger and retain the independent Q → A mapping.

| Input | Expected result |
| --- | --- |
| A or right Command-A | A or right Command-A respectively |
| Left Command-A | B once, with Command suppressed for B |
| Left Command-Shift-A | Shift-B |
| Left Command-Control-A | Original shortcut unchanged |
| Left Command-Q | Command-A, without triggering B |

On December 12 the bundled simulator from `ed9699244` accepted both minimal configurations. With `(defsrc lmet rmet lsft a b q)`, use a base layer that maps Q to A and leaves the other keys unchanged. Hold left Command, tap A, tap Q, release Command, with 20 ms between events.

- Replacing the A action with `(switch ((input real lmet)) b break () a break)` selected B but left Command down for B.
- Adding `(defoverridesv2 (lmet a) (b) (lsft rsft lctl rctl lalt ralt rmet) ())` to the original layer released Command for B but also converted the A produced by Q into B.

These are simulator counterexamples to two simple implementations. Next, try matching the physical source before rewriting modifiers. Require balanced down/up events, restored Command for the next key, both release orders and no late activation when an extra modifier is released. If that fails, scope worker support before changing storage. Keep unsupported triggers skipped.

Treat launching an app or URL as an action on the original trigger. Moving it to a single-key launcher grid adds a layer activation gesture. Test a direct Command-Shift-S launch alongside bare S, a different app condition and an unrelated working mapping. Keep arbitrary shell execution out of scope.

### Home Row Mods roadmap

**Goal.** Let someone start with Copy and Paste, keep typing normally and adjust only what gets in their way. Use the current model directly and keep deliberate customizations intact. The work below is proposed for 1.6 discovery. No default change has been approved.

[Pascal Getreuer’s guide](https://getreuer.info/posts/keyboards/hrms-are-hard/index.html) explains why overlapping keystrokes are ambiguous. When typing “for,” someone may press O before releasing F. If F comes up first, they probably meant `fo`. If they finish tapping O while F is still down, they may have meant ⌘O. KeyPath already supports both press and release decisions, fast typing protection, per-finger timing, Caps Word and home row layers.

#### 1.6 · Correct the basics first (P0)

1. **Make the first shortcut work.** Batch 9 corrected the written examples. Verify J + C for Copy and J + V for Paste on the default US layout in the generated pack. Explain why the opposite hand matters. Keep F + C and A + Tab out of default examples. F and C share a hand, and Tab has no hand assignment. Resolve the differing A, S and D assignments in PackRegistry and HomeRowModsConfig against generated output. Reconcile the pack preview, editor, overlay and [Home Row Mods](../../guides/home-row-mods.md), [Concepts](../../guides/concepts.md), [Use Cases](../../guides/use-cases.md) and [Packs](../../guides/packs.md) guides against the generated bindings. Start with generated US bindings for J + C and J + V after a pause in both activation modes. Use F + C and A + Tab as negative controls. Keep On Press at 150 ms pending typing trials. Explain the learning curve and possible delay. Remove guarantees of zero misfires.
2. **Make timing controls predictable.** Check both ends of the Typing Feel slider against generated output in Off, On Press and On Release. Separate the pause required before a shortcut from the time allowed to finish it. Show only effective values in Hold timing → Details. Switching views must preserve custom values and disabled protection.
3. **Separate repeat from roll protection.** The bundled Kanata supports `tap-repress-timeout`, but KeyPath currently omits it from both opposite-hand actions. Add opt-in generation and label it “Tap again and hold to repeat.” Test presses inside and outside the repeat window in both modes. Confirm disabled repeat leaves existing output unchanged and that rolling onto a different key still follows the selected hand policy.
4. **Stop misleading calibration advice.** A same-hand roll or early release can be a correct letter. A timeout can also produce a letter. Show observations in HRM Insights, withhold suggestions when intent is unknown and never recommend a tap offset that the active mode ignores. Verify each suggested change affects the intended key in generated config and replay.

#### 1.6 · Make setup and tuning easier (P1)

- **Offer three starting points.** On US QWERTY, offer Just Command (F, J), Shortcuts (S, D, F, J, K, L with dedicated Shift) and Full Home Row (all eight). Show the selected layout’s labels. Preserve custom assignments and timing when changing the enabled keys. Check conflicts, undo and relaunch, including Vallack-managed settings.
- **Compare activation modes.** Keep Responsive (On Press, 150 ms) as the baseline. Test Balanced (On Release, 250 ms) alongside On Release at 150 ms to isolate the effect of the longer window. Keep fast typing protection at 150 ms for all three. In KeyPath’s opposite-hand modes, expiration produces a letter. A longer window gives a shortcut more time to finish and can delay an isolated letter.
- **Let Shift work during typing.** Compare the current protection with a shorter window and an opt-in Shift exemption. Apply the override to keys assigned Shift, including custom positions. Check mid-word capitals, ordinary rolls and accidental shortcuts. Leave Command, Control, Option and layer protection unchanged. Point people typing acronyms or identifiers to Caps Word.
- **Guide calibration.** Start with the reported problem (accidental shortcuts, missed shortcuts, capitalization or delay). Ask for a short supplied passage, deliberate shortcuts and mixed-case words such as `iPhone`. Replay those timings locally against candidate settings. Show before/after error counts and delay, offer Try Again, Apply and Undo, and leave settings untouched on cancel or insufficient evidence. Capture only an explicit practice session, prevent real shortcut side effects and discard raw input afterward.

#### Evidence for the default decision

December 13 · The installed 1.5.1 simulator (build 15, `1278105c3`) produced these results with isolated configurations based on the catalog. Times are milliseconds from the first key down after a pause. The two 150 ms columns use different activation modes.

| Input | On Press 150 ms | On Release 150 ms | On Release 250 ms |
| --- | --- | --- | --- |
| F↓ O↓ F↑ O↑ at 0, 50, 85, 120 | ⌘O | fo | fo |
| F↓ O↓ O↑ F↑ at 0, 50, 85, 120 | ⌘O | ⌘O | ⌘O |
| J↓ C↓ C↑ J↑ at 0, 50, 100, 125 | ⌘C | ⌘C | ⌘C |
| J↓ C↓ C↑ J↑ at 0, 100, 185, 220 | ⌘C | jc | ⌘C |
| Hold J alone for 300 ms | j at 150 | j at 150 | j at 250 |

Repeat these cases against generated configurations. Add same-hand rolls, recent typing, repeated letters, multi-modifier shortcuts and releases after interruption to [HRM release QA](../testing/hrm-settings-release-qa.md). Require balanced key-up events and unchanged saved configurations after upgrade.

**Before changing new setups**, run the same exercises with new and experienced users in varied preset order. Record accidental shortcuts per 1,000 typed characters, missed shortcuts per attempt, median and 95th-percentile decision time, and perceived delay. Compare results per person. Keep On Press as the default if fewer accidents come at the cost of more missed shortcuts or unacceptable delay, or if evidence is inconclusive. Simulator results alone cannot settle that tradeoff.

#### Beyond 1.6 · Follow-up experiments (P2)

| User need | Experiment and acceptance check |
| --- | --- |
| Switch apps, open Spotlight or navigate fields | Define how Tab, Space, Return and Backspace interact with pending holds. Test ⌘Tab, ⌘Space and ⇧Tab alongside ordinary spaces, edits and line breaks. |
| Use shortcuts with a mouse | Evaluate Command-click and Shift-click with a physical mouse or trackpad. Check for stray letters, unintended clicks and stuck modifiers. |
| Keep frequent letters single-purpose | Try bottom-row modifiers and a separate layer of one-shot modifiers. Compare errors and comfort with partial home row setups. |
| Combine layers and modifiers | Allow each key to hold a modifier or a layer. Verify both activation orders, release order, conflicts and overlay labels alongside existing Vallack layouts. |
| Play games without decision delay | Explore an app-specific bypass for tap-hold, layer-tap, tap dance and chords. Verify immediate key-down and safe release across focus changes. |

#### Revisit only with evidence

Defer speculative modifier presses until mouse trials show a need and transient Command or Shift cannot leak into other actions. Consider retro tapping only for missed long taps that survive timing adjustments. Treat automatic sentence capitalization as a separate opt-in feature. Add expert controls only for problems guided tuning cannot solve. Establish a measured baseline before considering learned tap prediction or replacing the existing Kanata decision logic.

### Other discovery

- Observe a first-time user granting access, creating a remap, discovering a held layer, resolving a conflict and undoing it. Measure time to a working first remap, help requests and wrong turns. Aim for under one minute after permission approval. Prioritize repeated failures.
- Follow [#1646](https://github.com/malpern-labs/KeyPath/issues/1646) and [ADR-048](https://github.com/malpern-labs/KeyPath/blob/master/docs/adr/adr-048-opt-in-per-keyboard-rules.md) before enabling per-keyboard actions. Use the ESP32 and a second keyboard for overlapping presses, same-key holds and reconnects. Record missed, wrong and ambiguous matches and latency separately. Require safe fallback on ambiguity and investigate every wrong-device action before proceeding.
- Keep input monitoring opt-in. Revisit engine integration and settings only after reviewing the data. Defer broader Kanata parity and manager consolidation unless a measured user problem calls for them.
