# KeyPath development workflow

| Machine | Use it for |
| --- | --- |
| Air | Interactive Swift and UI work in a dedicated worktree. Keep the local SwiftPM cache warm and run focused tests before installing a candidate. |
| Mini | Required macOS CI, signed builds when the Air is busy, and desktop QA in the VM lab. |
| Linux | Documentation, shell and Python checks, and analysis of sanitized test logs. Use Apple hardware for Xcode, SwiftUI/AppKit, Metal, signing, and live remap verification. |

## Parallel development

Start with one lead and up to two other agents. Use fewer when work depends on a shared decision. Follow [AGENTS.md](../AGENTS.md) for repository gates and [PR invariants](process/agent-pr-invariants.md) for integration.

1. **Split by behavior.** The lead picks independent changes, names the owner of each subsystem and identifies the test that would disprove each fix. Each PR should be safe to merge or revert alone. If two changes need the same schema, persistence transaction or engine contract, agree on that contract first and land its prerequisite separately.
2. **Isolate the work.** Give each writer a dedicated worktree from freshly fetched `origin/master`, a private build directory and isolated test fixtures. Reserve shared files such as the string catalog for one writer at a time. Pause and tell the lead when scope crosses a boundary. Never edit another agent's checkout during implementation.
3. **Overlap waiting with useful work.** While one change runs through CI or the VM, another can be implemented or reviewed. Check `build-slot status` before allocating builds and use `build-slot` for every Swift or Xcode build and test. Stop Poltergeist before parallel work. Break implementation into small independent changes and run filtered tests as each is complete. If resources fill up, switch to review or documentation.
4. **Assign verification explicitly.** The lead or a designated QA agent owns the VM lease, build identity and evidence. Use a warm guest for routine remaps and a fresh one for consent, installation or release checks. Give the ESP32 one operator. Verify the assignment, guest keyboard, focus and release state before authorized input. Stop on uncertainty. Detach and verify host return, then close only the lease you own. A routing probe proves no keystroke behavior.
5. **Review across owners.** Someone other than the author checks the diff, failure paths and evidence. Return defects to the owner. Run the repository review gate and required full checks for each PR. The lead resolves dependencies, verifies the merge queue and coordinates one deployment owner. Recheck the combined revision when changes interact. Use Developer ID signing for internal builds. Reserve notarization for distribution, release candidates and trust checks.

For every assignment record the issue or hypothesis, owner, branch and base SHA, allowed files, dependencies, shared resources, expected outcome and stopping condition. Hand back the tested commit, checks and results, evidence location, elapsed and blocked time, remaining risk and cleanup status. Distinguish local, CI, installed and live verification.

After a batch, compare time from selection to verified merge, first-pass CI, build-slot and VM waits, regressions and conflict rework against similar previous changes. Record unknowns explicitly. Reduce concurrency when integration or review queues grow. Add another agent only when independent work and spare capacity justify it.

## Air inner loop

Keep one owner for installed-app changes during an iteration. Other agents can
edit and run focused checks in their own worktrees.

1. Pick one concrete defect or small related group. Record the expected behavior and reproduce it before editing. For a bug, add a regression test that fails for the actual defect.
2. Fix through the existing owner. Launcher edits must go through RuleCollectionsManager's configuration transaction, merging into the latest state while holding its lease. Never save RuleCollections.json alone or bypass the handwritten-configuration preservation guard.
3. Run the narrow relevant tests. For tour layout, include scene geometry, the production hero layout, and composed-screen snapshots. Do not repeat broad tests without a new reason.
4. From the Air, use `Scripts/ui-deploy.sh` for a UI-only change and
   `Scripts/quick-deploy.sh` for a normal local app deployment. Quick deploy leaves the
   installed app running while Swift and any requested Rust bridge compile.
   It stops the app only after checking the build outputs. If you are
   building a signed bundle on the Mini for the Air, use
   `Scripts/air-iterate.sh`. Add `--no-build` to transfer a matching signed
   bundle already in `dist/`. The script preserves a rollback copy, checks the
   installed executable, and verifies the running session. For builds that
   change the Rust engine or host bridge, use a full signed app bundle.
   Keep the Air awake during keyboard checks and record the installed binary
   hash, source revision, and tracked modifications.
5. Use **Help → Preview KeyPath Tour…** for visual iteration. Page buttons jump directly to any of four pages; the State picker selects fresh, installed, app-selected, failed-save, existing-setup, or saved-but-inactive fixtures. Changes stay in memory. Closing the preview does not mark onboarding complete. The real Replay Tour remains the integration check for durable saves.
6. Verify the actual installed UI at a fixed window size, all four pages and the affected state. Compare ordinary key bounds, including after selecting an app and navigating backward. Confirm saves in both metadata and generated config, then remove temporary test mappings through the same UI and verify cleanup in both files.
7. Report what changed, tests and live checks completed, exact installed build, and any remaining blocker. Update the checked-issues list with evidence. “Code tested” and “installed and visually verified” are separate states.

## Mini verification and CI

Use [`vm-lab keypath daily`](testing/remote-installer-lab.md#daily-ui-and-remapping)
for signed swaps and remap checks on a warm guest. Reserve fresh guests for
onboarding, normal consent, installer, reboot, and release qualification.
Before `daily --fresh` or `create`, [check the installer commit in the Mini’s tenant repository](testing/remote-installer-lab.md#check-the-source-before-a-fresh-guest).
The recorded run took 13.69 s to swap and 18.22 s to verify remapping after the
build and guest were ready. Its full signed build took 4m 45s and fresh guest
preparation took 9m 32s. A fresh guest and a complete signed build belong on
the path only when the change needs them.

For trusted branches in this repository, the macOS jobs behind the required
`build-and-test` and `code-quality` checks run on the Mini. Both Mini
runners take full Swift test jobs, so two PRs can test at once; quality
runs on whichever runner is free. GitHub-hosted macOS covers fork PRs and
the configured outage fallback. CI runs directly on the Mini. The VM lab
provides separate desktop evidence. The docs-only classifier serves the
required check names without scheduling the full macOS jobs for docs changes.

Each Mini runner keeps a separate `keypath-rust-tests` directory in its runner
workspace. Only the Rust test step sets `CARGO_TARGET_DIR`. Both locked Cargo
test commands still run every time. Compare runs on the same runner in the
**Kanata Artifacts** job summary. Rust step time includes target setup and both
test commands. A warm target means matching inputs, and Cargo may still
compile missing products. Check its step log for compilation details. Swift
test bridge preparation is measured separately on the Mini and includes
verification or a rebuild. The next job clears products above 4 GiB or
when the bridge fingerprint changes (including engine, lockfiles, SDK, flags
and tools). Hosted jobs and failed cache preparation use Cargo's normal
checkout paths. Release builds and the verified Swift test dylib stay separate.

Local safe test runs share one verified test dylib per account in
`~/.cache/keypath-test-bridge-v1`. The first checkout builds under a lock.
After three minutes of contention a waiter falls back to its own builder.
Other worktrees verify their own copy by digest, load and passthrough before
use. Swift edits can reuse it. Dirty bridge inputs, a different Kanata pin
in the checkout, custom bridge features, Cargo overrides or configuration
use the checkout builder. Set `KEYPATH_LOCAL_BRIDGE_CACHE=0` to bypass
sharing. An explicit `KEYPATH_SESSION_TEST_BRIDGE_PATH` still wins.
The printed local bridge duration precedes the Swift runner timer. App,
release and Rust test builds never consume this shared test library.

For a focused parallel XCTest run, use
`build-slot -- env KEYPATH_TEST_FILTER=MyTests SWIFT_TEST_ARGS=--parallel ./Scripts/run-tests-safe.sh`.
Use whitespace-separated flags. Each `-Xswiftc ARG` pair in `SWIFT_TEST_ARGS`
also goes to the separate test build so compile-time conditions apply before
`swift test --skip-build`. Filters and parallelism stay on the test command.
For other build options in `SWIFT_TEST_ARGS`, such as `--sanitize` or `-Xcc`,
set `KEYPATH_TEST_PREBUILD=0` to compile and test in one invocation.
Check the printed filter and Swift arguments. Both `run-tests-safe.sh` and
`test-full.sh` reject positional arguments before starting a build.

For parallel agent work, give each agent its own worktree and build directory.
Run focused tests before allocating a full macOS build. Record queue wait,
build time, and test time separately when investigating a slowdown. Use one
full Swift job per Mini runner. Avoid stacking extra compiles on the Mini
when both are busy. On December 12, 2026, the two merge-queue Swift jobs for
#1696 and #1697 overlapped by 2m 41s and both passed. Keep the lab under
one owner and start guest preparation alongside independent work.

On the 24 GB Air, schedule one full suite at a time. In the December 13
Home Row Mods batch, overlapping full runs hit the 240-second test watchdog.
One conversion benchmark took 37.4 seconds against a recent median of 12.3.
Keep the other agents on implementation, review, Linux replay or the Mini lab.
If an overlapping run times out while tests are advancing, check the log for
failures and retry the same suite on the warm worktree with
`build-slot -- env TIMEOUT_SECONDS=600 ./Scripts/test-full.sh`.
Keep the checkout unchanged through the entire build and test run. Stage
review fixes separately, then rerun on the final revision.

## Portable checks on Linux

The Linux box has a canonical checkout at
`/home/malpern/local-code/keypath-validation` with origin
`malpern-labs/KeyPath`. Refresh master with `git pull --ff-only origin master`
before checking it. Use a separate worktree at the exact revision for a branch
or for concurrent work, and report the revision checked. This checkout needs
neither the Kanata submodule nor signing credentials for the following checks.

```bash
cd /home/malpern/local-code/keypath-validation
export PYTHONDONTWRITEBYTECODE=1
python3 -m unittest Scripts.tests.test_generate_keyboard_detection_index \
  Scripts.tests.test_check_app_intents_metadata Scripts.tests.test_test_deadline
python3 Scripts/lab/tests/scenario-result-tests.py
python3 Scripts/lab/tests/scenario-report-tests.py
bash Scripts/lint-no-sleep.sh
```

Verified on Linux at KeyPath `8d336c5f` on November 20, 2026. All 25 tests
and the shell lint passed. Use these checks during development and keep the
required PR checks as the merge gate.

## Verified shortcut-save defect (2026-10-11)

Deleting a launcher mapping directly saved RuleCollections.json while leaving keypath.kbd unchanged. The next tour save was correctly rejected by the reproducibility guard. `LauncherStoreTransactionTests.testDeleteCommitsGeneratedConfigAndAllowsNextTourSave` failed both assertions before the fix. The store and launcher customization now use the canonical transaction. Queued edits merge into the latest configuration; a rejected write keeps the previous visible mappings and reports an error.

Regression coverage also checks queued delete/add operations and byte-for-byte preservation of an unreproducible config and its JSON. The preview model has no configuration manager, installer, or onboarding-gate dependency; it supplies presentation-only action callbacks to the production dialog.
