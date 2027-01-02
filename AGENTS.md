# AGENTS.md

These instructions are the single source of truth for all agent sessions in this
repository, including Codex and Claude. Do not duplicate repo policy in
`CLAUDE.md`; update this file instead.

## Web Search Tooling
- Always use `web_search_request` for any web lookups.
- Never call the deprecated `tools.web_search` tool. Treat it as unavailable.
- Do not pass the CLI flag `--search`. Rely on the feature flag or config instead.

Rationale: older CLI/tooling may still expose `tools.web_search`, which prints a deprecation warning. Enforcing `web_search_request` avoids the warning and keeps behavior consistent.

## General
- KeyPath is a macOS 27 keyboard remapping app built with SwiftUI and a Kanata
  engine. It has one runtime: Kanata in an unprivileged user-session worker
  launched from KeyPath.app. There is no backend switch. The privileged helper,
  daemon, and VirtualHID stack is retired
  ([ADR-045](docs/adr/adr-045-retire-privileged-runtime-stack.md),
  [ADR-047](docs/adr/adr-047-pre-release-cleanup.md)); public 1.0.1 still ships
  it, but current builds do not. Do not reintroduce it.
- User config: `~/.config/keypath/keypath.kbd`.
- Logs: `~/Library/Logs/KeyPath/keypath-debug.log`.
- Keep diffs minimal and focused. Preserve directory layout and script entry points.
- Update docs/tests when behavior or commands change.

### Before changing a shared decision or write

- Name the decision and trace a current caller to the owner and the effect.
  Check another entry point when one exists. Start with the
  [ownership guide](docs/architecture/decision-ownership.md).
- Extend the owner once. A new method, option, screen, command, cache or
  fallback must not independently choose a winner, bypass the write path
  or reinterpret success. Make genuine differences explicit inputs.
- Prove equivalent requests agree through the callers. When moving a
  decision, delete the old path and narrow its test allowance in the same
  change. Protect a replacement API before migrating its first caller.
  Keep enforcement in the compiler or the existing test suite.
  Record the evidence in the [PR checks](docs/process/agent-pr-invariants.md).

### Bug Investigation
1. Check logs first (`~/Library/Logs/KeyPath/keypath-debug.log`).
2. Trace the full code path, including actor hops and async boundaries.
3. Fix both the proximate cause and the deeper cause.
4. Document durable bugs or architectural lessons in `docs/bugs/` or `docs/adr/`.

## Build, Deploy, and Release Workflow

Use the narrowest workflow that matches the task. Do not run the full notarized
release path for ordinary UI/code iteration.

- Use the Air for interactive Swift/UI work with an incremental build.
- Use the Mini for the full macOS CI lane and signed VM checks. Reuse a warm
  guest for daily remapping and reserve fresh guests for onboarding, consent,
  installer, and release qualification.
- Use Linux for portable checks and log analysis. The verified checkout and
  commands are in the [development workflow](docs/ITERATION_WORKFLOW.md).

When a change needs the full local gate (see below), run
`python3 -B Scripts/fleet/fleet.py verify` from the Air or the Mini on a trusted,
clean, pushed task branch. It picks the less busy Mac, skips the Air on battery
and runs the Linux checks at the same time. See [scheduling and fixture reservations](docs/ITERATION_WORKFLOW.md#scheduling-a-committed-change).
Keep local incremental tests under build-slot. Use the shared controller
reservation for physical harnesses and preserve every per-input safety check.

When running a parallel development batch, keep an independent evaluator.
After each run report **resource use** and **issue severity** as separate
letter grades with evidence, impact, corrective action and any coverage gaps.
Use the [grading rubric](docs/ITERATION_WORKFLOW.md#evaluating-a-run).

### 1. Inner Loop: local development
Use for Swift/UI changes while iterating:
```bash
swift build
./Scripts/test-fast.sh --changed
python3 Scripts/check-accessibility.py
```

Notes:
- Use test filters aggressively while implementing. Prefer `./Scripts/test-fast.sh
  --changed` or a named area such as `./Scripts/test-fast.sh rules`,
  `./Scripts/test-fast.sh ui`, or `TEST_FILTER=SomeTests
  ./Scripts/run-tests-safe.sh` over full-suite reruns after every edit.
- Run `./Scripts/quick-deploy.sh` only when you need to inspect installed app
  behavior. It is not required for model/parser/service-only changes.
- For visual SwiftUI/AppKit iteration, prefer `./Scripts/ui-deploy.sh`. It
  builds only the KeyPath app product, deploys to `/Applications/KeyPath.app`,
  signs locally, and restarts the app if needed. It intentionally does not
  notarize and does not refresh the CLI or Rust host bridge.
- `quick-deploy.sh` updates `/Applications/KeyPath.app`, re-signs locally, and
  restarts KeyPath only if it was running. Its default scope is app-only; set
  `KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=full` when you need the older broad package
  deploy that refreshes companion binaries. It signs with Developer ID when
  available, otherwise Apple Development, so macOS keeps permissions across
  deploys. Switching identity needs one re-grant (`tccutil reset`, then add the
  app again). A machine with neither certificate falls back to ad-hoc and loses
  permissions on every deploy.
- Canonical build, test, deploy, and release scripts use the Xcode that
  `xcode-select` points at (`Scripts/lib/xcode.sh`); there is no version pin.
  They refuse Command Line Tools: KeyPath needs a full Xcode with the Metal
  toolchain (`Scripts/ensure-metal-toolchain.sh`). Set
  `KEYPATH_DEV_XCODE_DEVELOPER_DIR` to build with another Xcode without
  changing the machine-wide selection. An exported `DEVELOPER_DIR` also wins,
  because `xcode-select -p` reports it; the scripts print the Xcode they chose.
  Keep each build machine's `xcode-select` on the Xcode you want builds and CI
  to use, not a beta. Signed builds record `XcodeVersion` and `XcodeBuild` in
  `BuildInfo.plist`.
- The retired privileged helper, `kanata-launcher`, and LaunchDaemon plist are
  gone from the package (ADR-047); `quick-deploy.sh` removes any copies an older
  deploy left in `/Applications/KeyPath.app`.
- Use Poltergeist only for focused single-agent Swift/UI iteration:
  `poltergeist start`, edit, then `poltergeist wait keypath`. Stop it before
  release work, runtime/service work, broad tests, or parallel agents.
- Before opening a code PR, run the focused tests for what you changed, then
  `./Scripts/pre-push-check.py`. It takes seconds and runs the quick checks CI
  runs: no sleeps in tests, accessibility identifiers, string catalog,
  SwiftFormat, public pages that name a held rule, and
  `PerRuleOptionCoverageTests` with the lint tests. The string check needs a
  Debug build of your latest source. The tests run from your last test build,
  which must have the latest rules code, catalog and lint tests; any focused
  `run-tests-safe.sh` run makes one. Both fail when the build is missing or
  old. GitHub runs the full suite on the PR and again in the merge queue, so a
  full local run is not required.
- Do run the full gate locally once, with `./Scripts/test-full.sh` or
  `fleet.py verify`, before a PR that changes the engine or host bridge,
  install or repair, the runtime lifecycle, or the test runner and shared test
  support. Those failures are slow to diagnose from CI.
- For docs-only changes, check affected paths and links and run the review gate.
  The CI docs classifier determines whether the PR needs the macOS jobs.
- Before those final checks and before opening/watching a PR, fetch
  `origin/master` and confirm the branch is current:
  `git rev-list --left-right --count origin/master...HEAD` should report `0` as
  the first number. If not, rebase or merge first so CI and review run only once
  on a mergeable branch.
- Avoid notarized builds until after merge unless the task explicitly needs
  Developer ID/Gatekeeper behavior.
- SwiftFormat is pinned to 0.61.1 (`mise.toml`). Match the pin before formatting;
  a different version can reformat unrelated code.

### Worktree Hygiene (one thread ⇄ one worktree ⇄ one `.build`)

- Each concurrent agent/session works in its **own git worktree** with its own
  `.build`. Never point two threads at the same checkout.
- The **main worktree** (`/Users/malpern/local-code/keypath`) is
  **integration-only**: keep it on `master` for merging and pulling. Do NOT do
  feature work or run `swift build`/`swift test` there — that is the root cause
  of SwiftPM lock/CPU contention and cross-thread collisions.
- Create work in a fresh worktree under `~/local-code/keypath-worktrees/`:
  `git worktree add -b <branch> ~/local-code/keypath-worktrees/<name> master`;
  build and open the PR from it. **Never put a worktree in `/tmp` or
  `/private/tmp`.** macOS empties it on restart: on 2026-11-20 a restart of the
  Air deleted 49 worktrees there, with any uncommitted work in them.
- Commit and push early. Commits survive a lost folder because branches live in
  the main repository, but uncommitted edits and unpushed branches exist only on
  that machine.
- After a PR merges, prune its worktree: `git worktree remove <path>`. It refuses
  when there is uncommitted work — that is a feature: inspect that work before
  deleting; never `--force`-remove blindly. Gate pruning on the **PR being
  merged**, not `git branch --merged` (squash-merges are not `master` ancestors,
  so that misreports them).

### VM Lab Concurrency (mandatory admission path)

- Before admission, follow the [pre-run iteration policy](docs/testing/remote-installer-lab.md#pre-run-iteration-policy).
- On the Mini, use `vm-lab keypath daily` for daily UI and remapping.
  It reuses the verified warm guest and supports signed build swaps. Close
  it with `vm-lab keypath daily --close`. Use
  a fresh clone for onboarding, permission changes, and release qualification.
  Follow the [VM lab guide](docs/testing/remote-installer-lab.md#daily-ui-and-remapping).
  The installed checkout is `/Users/malpern/local-code/vm-lab-prepared` on
  `main`; confirm with `vm-lab --version`. After a signed swap, retain the
  replacement hashes and receipt. Run the
  [virtual-remap harness with the verified SDK transport](https://github.com/malpern/vm-lab/blob/main/docs/LAB-MAP.md#41-daily-remap-iteration-the-one-fully-working-route)
  once and record splash evidence separately. Keep the owned guest during
  the iteration batch; close it afterward and verify complete cleanup. Do not
  repeat two-hour expiry qualification for ordinary development. Candidate
  isolation results are not installed-launcher results; preserve that distinction
  and keep the base fingerprint check intact.
- For GUI tests, verify the desktop is unlocked before first launch. A trusted
  automation bridge can report ready while the guest is on the lock screen.
  Use the [smoke checklist](docs/testing/remote-installer-lab.md#desktop-smoke-checklist)
  to capture the splash and verify consent and remapping on the same clone.
  For Mapper verification, record the signed candidate's commit and executable
  hash, the steps tried, the observed output before and after relaunch, and a
  screenshot or clip. Give the fresh reviewer the expected behavior and the
  running candidate so they can exercise the flow independently.

- The lab now lives in its own repository and serves several projects. All
  disposable KeyPath VM work must go through the installed `vm-lab` CLI, which
  takes the tenant first: `vm-lab keypath <command>`. Do not create
  installer-test VMs with raw `crabbox`, `tart`, `prlctl`, `keypath15`,
  `keypath26`, or `keypath27` commands; those bypass the shared provider
  admission contract.
- KeyPath declares itself to the lab in `.vm-lab.tsv` at the repository root:
  the artifact its installer must contain, the command that admits a lane, and
  the managed-policy generator and verifier. The lab knows nothing about KeyPath
  beyond that file, so a change there is how KeyPath changes lab behaviour.
- Before requesting a VM, run `vm-lab keypath list`. Create it with the explicit
  commit, signed installer, lane, and desktop requirement documented in
  `docs/testing/remote-installer-lab.md`.
- Provider capacity is centrally enforced on the mini: one Tart lease and two
  Parallels leases by default. `create` exits 75 with `capacity_busy` and the
  current owners when full. Treat that as an infrastructure wait, not a KeyPath
  failure: continue non-VM work or retry after the owning lease is destroyed or
  expires. Never stop, adopt, or mutate another agent's lease.
- For separately created guests, the lease manifest is the reservation. Collect artifacts and
  call `vm-lab keypath destroy <lease>` when finished; do not leave a VM
  running for another agent to infer ownership.
- What stays in `Scripts/lab` is KeyPath's own: scenarios, MDM policy, the
  dashboards, and `host-disk-reserve`, which CI calls directly so that CI does
  not depend on the lab being installed on the runner.

### PR Workflow & Git Safety

- CI normally runs on the mini's self-hosted runners. While they are
  unavailable, the repo variable `KEYPATH_CI_RUNNER=hosted` moves both required
  jobs to GitHub's `xcode-27` image (see the header of `.github/workflows/ci.yml`).
  Delete the variable when the mini is back.

- Follow the invariants in `docs/process/agent-pr-invariants.md`. Step-by-step
  reference: `docs/process/agent-pr-workflow.md`.
- **Standing authorization for KeyPath development.** For requested work, open
  the PR, resolve review findings, verify required checks and merge through
  the queue without asking again. Honor any narrower user instruction such
  as review only, hold the merge or skip deployment. Never bypass checks.
- After merge, fast-forward clean local `master` and deploy from it without
  another permission request. For a parallel batch, one lead deploys once
  after the batch settles. Use `build-slot -- env KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=full ./Scripts/quick-deploy.sh`
  for a combined signed internal build. Verify the installed commit, signature
  and runtime. Keep public release, update publication and distribution
  separate. They still need an explicit user request.
- For a published Codex review include the exact commit trailer
  `KeyPath-Review: Codex` (e.g. `git commit --trailer "KeyPath-Review: Codex"`).
  The queue blocks a marked commit without a completed review. An unmarked
  commit uses Claude and cannot start a late Codex publication.

- Claude and Codex are approved alternatives. To select Codex, run
  pre-push checks, push the clean branch, then run
  `./Scripts/review-gate.sh --codex --publish` before opening the PR.
  Only a successful maintainer status on the reviewed head and merge base
  satisfies the GitHub review job. Re-review after changes. Never switch
  providers to dismiss findings or count a partial review as a pass.
- Before creating any PR, run `./Scripts/review-gate.sh` against the branch
  diff and address findings. If local review tooling is unavailable, exit code
  2 means `remote review gate selected`; record that in the PR and do not merge
  until GitHub `claude-review` passes.
- Do not report missing local review tools as a PR issue. The actionable gate
  state is `remote review gate selected`; the GitHub `claude-review` check is
  the enforced reviewer in that path.
- Run the review gate once, when the change is complete, and batch every fix
  from it into one push. Re-run it only if those fixes changed logic, not after
  each small edit. Each run takes 5–10 minutes.
- Review comments marked minor, non-blocking or optional do not need a push.
  Reply once in the PR if a decision needs recording. GitHub `claude-review`
  comments only when it finds a blocking defect; a passing check with no
  comment is its approval.
- Before pushing, run `./Scripts/pre-push-check.py` so those checks fail locally
  in seconds instead of after a full CI run.
- Merge with `gh pr merge <n> --auto --merge`. Once `build-and-test` and
  `code-quality` pass on the PR, it joins `master`'s merge queue (enabled
  2026-11-21, after the repository moved to the malpern-labs organization).
  The queue runs CI again on the PR combined with the latest `master` and any
  PRs ahead of it, up to 3 at a time, and merges only if that passes. This
  catches PRs that pass alone but break together: on 2026-11-21 #1592 and
  #1575 each passed CI and together broke master's test build. Do not update a
  branch just to merge it; resolve real conflicts only. A PR
  whose CI ran before a change to `.github/workflows/ci.yml` needs `master`
  merged in to pick that change up.
- Git guardrail hooks in `.claude/settings.json` block commits on `master`,
  force-pushes to `master`, `reset --hard`, and `clean -f`.

### Kanata Fork Safety

- The kanata submodule (`External/kanata`) tracks `keypath/bundled` on
  `malpern/kanata`. Treat `keypath/bundled` like `master`: never force-push it.
- Before pushing to any remote branch in the fork, verify the push is a
  fast-forward: `git log --oneline <source>..<target>`.
- If commits would be lost, cherry-pick instead. The `main` branch in
  `kanata-pr` may diverge from `keypath/bundled`; they are not interchangeable.

### Swift Build/Test Performance

- Prefer targeted tests while iterating:
  `swift test --filter <TestClassOrMethod>`
- Run the full Swift suite locally for release candidates and the riskier
  changes listed under [Inner Loop](#1-inner-loop-local-development). GitHub
  runs it for every code PR.
- Run every `swift build`, `swift test` and other multi-minute compile through
  `build-slot` (installed from dotfiles on the maintainer's Macs; where it is
  not installed, run the command directly):
  `build-slot swift test --filter FooTests`,
  `build-slot -- ./Scripts/run-tests-safe.sh`.
  It allows a few at a time per machine (3 on the Air, 4 on the Mini) and makes
  the rest wait; `build-slot status` shows who holds each slot. On 2026-11-20
  about 37 agent processes building at once stalled the Air until it was
  restarted, although every agent had been told to check for other compiles
  first. While waiting, do work that does not compile, or move to the Mini.
- Do not delete `.build` or run clean builds unless diagnosing cache/build-state
  problems; preserving incremental build products is usually faster.
- **Every new or changed test is isolated.** It must pass alone, in parallel and
  in any order. Give it its own temporary directory and its own defaults suite
  or store; never write to the real `$HOME`, `~/Library`, `UserDefaults.standard`,
  the Keychain or launchd; never rely on a `.shared` or `.default` instance that
  another test changes; derive paths, ports and identifiers from the test.
  KeyPath's suite shared state for months, which forced CI to run one Swift test
  job at a time and took review item P9 to undo. Do not add to it.
- If a full suite stalls after compilation, triage it as a test failure/hang,
  not compile slowness. Capture the failing test name and log path in the
  handoff.

### 2. Release Candidate: signed local testing
Use this path for release testing or when notarization is requested. Routine
internal batches use the signed quick deployment above.
```bash
git fetch --prune origin
git pull --ff-only origin master
build-slot -- ./Scripts/release-candidate.sh
```

Run this from the intended `master` worktree. If another worktree owns `master`,
pull and deploy there instead of from the feature worktree.

Defaults:
- runs `./Scripts/release-doctor.sh --release-candidate` before the expensive build
- skips screenshot regeneration (`SKIP_SNAPSHOTS=1`)
- skips Peekaboo screenshot generation (`SKIP_PEEKABOO=1`)
- skips Sparkle archive/appcast generation (`SKIP_SPARKLE=1`)
- skips website publishing (`SKIP_WEBSITE=1`)
- deploys to `/Applications/KeyPath.app`
- runs installed-app verification

Use opt-ins only when needed:
```bash
./Scripts/release-candidate.sh --with-snapshots
./Scripts/release-candidate.sh --with-sparkle
./Scripts/release-candidate.sh --with-website
```

If local worktrees/builds are consuming disk, inspect generated artifacts with
`./Scripts/cleanup-local-build-artifacts.sh` and delete them only with
`./Scripts/cleanup-local-build-artifacts.sh --apply`.

### 3. Ship: public release artifacts
Use the public release script only when producing public distribution artifacts:
```bash
./Scripts/release.sh --prepare <version>    # builds and notarizes the final files; publishes and installs nothing
./Scripts/lab/trial all --zip <that zip> --commit <sha> --from <public zip>   # prepare prints this line
KEYPATH_CONFIRM_XCODE=<build> ./Scripts/release.sh --publish <version>   # only after Micah says yes
```
Publishing sends out the very files that were prepared, and only if a whole trial
passed on that zip. Ask Micah once, after the trial has passed.

Publishing requires `KEYPATH_CONFIRM_XCODE` to equal the build of the Xcode that
made the files, which `--prepare` prints. Set it per invocation, never in a shell profile.
Only the person releasing sets it, after checking
that the Xcode is a released version; agents must not set it on Micah's behalf.
See `docs/process/release-process.md`.

This path may bump versions, regenerate screenshots, create Sparkle artifacts,
notarize, staple, deploy, tag, create a GitHub release, and publish website help
content depending on environment flags. It is intentionally slower than the
release-candidate path. `release.sh` runs `release-doctor.sh --ship`
automatically unless explicitly skipped for script debugging. Do not use
`--skip-notarize` for public releases. `Scripts/build-and-sign.sh` is the
lower-level artifact builder used by the release scripts.

### 4. Installed app verification
After any signed/notarized deploy, or when diagnosing a local install:
```bash
./Scripts/verify-installed-app.sh
```

It verifies:
- code signature
- Gatekeeper assessment
- stapled notarization ticket
- App Intents metadata in `Contents/Resources/Metadata.appintents`, matching the
  intents in `Sources/KeyPathAppKit` (skipped with `REQUIRE_NOTARIZED=0`, or set
  `REQUIRE_APP_INTENTS_METADATA` explicitly; 1.0.1 and earlier lack it, so set
  `REQUIRE_APP_INTENTS_METADATA=0` to trust-check those)
- exact installed KeyPath session parent and worker, with matching non-root UID
- private owned worker report, bound to launch nonce/PID/UID and canonical freshness
- the worker's engine socket (ADR-046): 0600 in a 0700 directory, held by that
  worker, no TCP listener, and the verifier's own connection refused (only the
  app that launched the worker may connect)

Runtime inspection requires Python 3 (override `KEYPATH_VERIFY_PYTHON` with its
executable path) and macOS `lsof`. It is read-only and never starts or repairs a
runtime. `keypath status` reports the app's own view of the runtime over its
control socket (handy for scripts), but release verification still uses this
script, which checks process ownership and the engine socket independently.

To try the installed app as a person would, run `./Scripts/qa-installed-app.py`.
It changes a setting, a pack option and three rules, waits for the running engine
to load them, and puts everything back. A full `quick-deploy.sh` runs it at the end
if KeyPath was running.
Before a release, and after changing the engine, the session or how keys are
handled, add `--typing` to press real keys on the ESP32 test keyboard, including a
save, a restart and an unplug in the middle. Real system sleep is not covered.
The keyboard's tools live on `codex/pico-hid-fixture`; keep a worktree of it at
`~/local-code/keypath-worktrees/hid-fixture`, or set `KEYPATH_HID_TOOLS`.
When that keyboard is out of reach, `Scripts/lab/virtual-typing-check.py` types on a
build in a virtual Mac and counts every letter. `release.sh` uses it instead when
`KEYPATH_TYPING_LEASE` names the lease, which only Micah may decide: it covers no
physical keyboard, unplugging or sleep.

For non-notarized local debug builds, skip distribution trust checks:
```bash
REQUIRE_NOTARIZED=0 REQUIRE_STAPLED=0 ./Scripts/verify-installed-app.sh
```

For trust-only diagnostics where KeyPath is not running yet:
```bash
CHECK_RUNTIME=0 ./Scripts/verify-installed-app.sh
```

### 5. Release QA CLI
For release-candidate and installed-app QA, use the CLI inside the installed app:
```bash
/Applications/KeyPath.app/Contents/MacOS/keypath-cli
```

Do **not** use `.build/debug/keypath-cli` for release QA that validates or
applies config. The debug CLI resolves bundled Kanata relative to `.build/debug`
and expects `.build/debug/Contents/Library/KeyPath/Kanata Engine.app/...`, which
does not exist in a normal SwiftPM debug build. The installed CLI resolves the
bundled engine from `/Applications/KeyPath.app` and matches the deployed app
under test.

### Short Commands

- `dd`: run `SKIP_NOTARIZE=1 ./build.sh`, then respond `Eye eye Captain!`
- `df`: run `./Scripts/quick-deploy.sh`, then respond `Eye eye Cap, fast deploying!`
- `ds`: development ship workflow for the current changes, end to end: branch
  off `master`, format/lint, commit, run the review gate, push and open PR,
  monitor CI, address feedback, merge through the queue and fast-forward
  `master`. Follow the signed internal deployment and verification steps in
  PR Workflow & Git Safety once per batch. Public distribution requires a
  separate explicit release request.
  See "Ship: public release artifacts".

Test targets: `KeyPathTests` (`Tests/KeyPathTests/`), `KeyPathSmokeTests`,
`KeyPathSnapshotTests`, and `KeyPathLayoutTracerTests`.

## Architecture & Patterns

### Responsibility Map

| Class | Responsibility |
|-------|----------------|
| `InstallerEngine` | The facade for all install, repair, uninstall, and system inspection |
| `RuntimeCoordinator` | Service orchestration and observable runtime UI state |
| `ServiceLifecycleCoordinator` | Start, stop, and restart Kanata |
| `ServiceHealthChecker` | Health checks and service state evidence |
| `ConfigReloadCoordinator` | Engine reload after rule changes |
| `KanataViewModel` | UI layer with observable properties for SwiftUI |
| `PermissionOracle` | Single source of truth for permissions |

### InstallerEngine Façade
- **Use `InstallerEngine`** for ANY system modification task:
  - Installation: `InstallerEngine().run(intent: .install)`
  - Repair/Fix: `InstallerEngine().run(intent: .repair)`
  - Uninstall: `InstallerEngine().uninstall(...)`
  - System Check: `InstallerEngine().inspectSystem()`
- **Do NOT use**:
  - `KanataManager` for installation/repair (it's for runtime coordination only).
  - `WizardAutoFixer` (deleted — call `InstallerEngine.runSingleAction()` directly).

For rule edits and pack changes, start with the
[decision guide](docs/architecture/decision-ownership.md) and the
[save pipeline](docs/architecture/configuration-save-pipeline.md).

### Opportunistic Manager Consolidation
- When a change naturally spans overlapping Manager/Coordinator/Service types,
  prefer moving the touched responsibility into the existing canonical owner and
  deleting the redundant bridge instead of adding another forwarding layer.
- Do not create broad "merge the managers" cleanup PRs. Consolidate only when
  already touching the area for a concrete behavior, reliability, testability,
  or compile-boundary improvement. See
  [ADR-043](docs/adr/adr-043-opportunistic-manager-consolidation.md).
- Exception until the first session-runtime release: the four cleanup steps in
  [ADR-047](docs/adr/adr-047-pre-release-cleanup.md) (macOS 27 minimum, retired
  stack, one permission set, backend-switching layers) are deliberate PRs.

### Services and Views
- Services are `static let shared` instances. Do not add a second way to
  construct or look one up.
- SwiftUI views reach the services in `ServiceContainer` (preferences, app
  keymaps, rule collections, icons, favicons) through `@Environment(\.services)`,
  not `.shared`, so previews and tests can swap them. Add a service to the
  container when a view needs it.
- About 50 older view call sites still use `.shared` directly. Move one to the
  environment when you are already editing that view (ADR-043); do not open a
  PR just to migrate them.
- Non-view code uses `.shared` or takes the service as an init parameter.

### Permissions
- **Always use `PermissionOracle.shared`** for permission checks.
- Never call `IOHIDCheckAccess` directly **outside of PermissionOracle**.
- Never read the TCC database. The reader was removed
  ([ADR-044](docs/adr/adr-044-remove-full-disk-access.md)); missing or inconclusive
  evidence stays unknown. Apple APIs and session-runtime capability reports are
  authoritative (see [ADR-001](docs/adr/adr-001-oracle-pattern.md)).

### Keyboard Visualization
- **Geometry follows selected `PhysicalLayout`** (user-selected layout ID).
- **Labels follow selected `LogicalKeymap`** (user-selected keymap).
- Do **not** add a UI toggle for this; treat it as a single consistent rule.

### Service Lifecycle Invariants
These apply to the session runtime, with `ServiceLifecycleCoordinator` as owner.

- For installer/repair changes, use
  `docs/process/installer-repair-state-matrix.md` as the review checklist.
- **Mutating installer actions must be postcondition-verified before returning success.**
  - Any action that can stop or restart Kanata must verify runtime readiness
    (`running + engine socket responding`) before reporting success.
- **Stale diagnostics must not outrank current runtime state.**
  - Log-derived input-capture issues only apply to a live current runtime. If
    Kanata is missing or stopped, install/start runtime services first.

### Lifecycle and Health Anti-Patterns

- Do not add `launchctl`, LaunchDaemon, or privileged-helper paths; install
  and repair go through `InstallerEngine` and the session runtime.
  One exception: `ExternalKanataService` runs `launchctl unload`/`disable` on
  the user's own Kanata LaunchAgent when migrating from a standalone Kanata.
  That agent is not KeyPath's, and nothing else can turn it off.
- Do not roll your own `pgrep`/`launchctl` health checks; use
  `ServiceHealthChecker`.
- Do not start, stop, or restart Kanata except through
  `ServiceLifecycleCoordinator`.
- Do not send engine reloads directly; use
  `ConfigReloadCoordinator.triggerConfigReload()`.
- Do not skip the engine reload after config changes; that causes stale config.
- Do not call `SMAppService.status` (launch at login) in a hot path; it is
  synchronous IPC and can block for 10-30 seconds. Use
  `SMAppServiceStatusProvider`.
- Do not call real `pgrep` in tests; use `KeyPathTestCase` base class.

### Testing
- **Mock Time**: Do not use `Thread.sleep`. Use `Date` overrides or mock clocks.
- Use the narrowest meaningful test command during iteration; prefer
  `swift test --filter <TestClassOrMethod>` for focused changes.
- Stop and diagnose hung suites. If a full run times out or stalls in an
  unrelated test, report the failing test and retain targeted evidence for the
  current change.

### Accessibility (CRITICAL)
- **ALL interactive UI elements MUST have `.accessibilityIdentifier()`**
- **Required for:** Button, Toggle, Picker, and custom interactive components
- **Enforcement:** Pre-commit hook + CI check (currently warning only)
- **Verification:** Run `python3 Scripts/check-accessibility.py` before committing
- **Rationale:** Enables automation (Computer Use, XCUITest, legacy Peekaboo) and ensures testability

## Documentation

Two doc systems exist:
- `guides/`: user-facing, published to `gh-pages`.
- `docs/`: developer-facing, `master` only.

Any user-visible feature needs a guide in `guides/`. Developer-only changes go
in `docs/` when they affect architecture or integration patterns.

Publishing: `guides/` content must be copied to the `gh-pages` branch to go
live. Use `Scripts/publish-guides.sh` or manually copy changed files to the
`gh-pages` worktree at `.worktrees/gh-pages`. The docs landing page
(`docs.md` on `gh-pages`) must be updated to link new guides. The script also
starts the `malpern.github.io/KeyPath` rebuild; after a manual push run
`gh workflow run keypath-docs.yml -R malpern/malpern.github.io`. Only a release
passes `--offline-feed`, which replaces the Help that released apps download.

Style: follow `docs/process/help-content-philosophy.md` -- user goals first, no
jargon, ASCII UI mockups. Guides need Jekyll frontmatter.

## Available External Tools

These CLI tools are available for agents to use on-demand. Do not add them as MCPs - just call them directly when needed.

### Poltergeist (Auto-Deploy)
Watches source files, builds, and deploys to `/Applications`. On the Mini,
use `brew install steipete/tap/poltergeist`. On the Air, use the portable
`poltergeist` and `watchman` already in `~/.local/bin`.

| Command | Purpose |
|---------|---------|
| `poltergeist start` | Start watching and auto-deploying |
| `poltergeist status` | Check build status |
| `poltergeist logs` | View build output |
| `poltergeist stop` | Stop watching |
| `poltergeist wait keypath --json` | Wait for the target and report its state |

Use `poltergeist start` during focused single-agent app or UI iteration.
Each build or test command takes its own `build-slot` slot when installed.
Start the watcher directly and let its commands acquire slots as needed.
After `wait`, verify the deployed build and the behavior you changed. Stop
the watcher before release builds, runtime or helper work, broad tests, or
parallel agent work.

### Computer Use (Preferred UI QA)

Use Computer Use for agent-driven UI testing and release QA. It reads the
macOS accessibility tree, can click accessible controls, and validates the same
automation hooks we need for 1.0 QA. Prefer Computer Use over Peekaboo unless
the user explicitly asks for Peekaboo or Computer Use is unavailable.

### Peekaboo (UI Automation)
Install the signed host CLI with `brew install openclaw/tap/peekaboo`.
For a standard desktop lab guest, use its own matched CLI and app bridge
and run `vm-lab --host malpern@localhost keypath ui <lease> -- preflight`
from the Mini before sending input. The lab's
[UI automation runbook](https://github.com/malpern/vm-lab/blob/main/docs/ui-automation.md)
lists the active guest pins and the Peekaboo 3 to 4 command changes.

| Command | Purpose |
|---------|---------|
| `peekaboo see --app KeyPath --json` | Screenshot plus accessibility element map |
| `peekaboo see --app KeyPath --mode window --no-elements --path shot.png` | Window screenshot only |
| `peekaboo click "Label" --app KeyPath` | Click by label (or `--on <id>` from a fresh `see`) |
| `peekaboo action AXPress --on "Label" --app KeyPath --foreground` | Press a SwiftUI button directly |
| `peekaboo type "text" --app TextEdit` | Enter text into an app |
| `peekaboo press cmd+s --app TextEdit --foreground` | Key chord |
| `peekaboo scroll --direction down --amount 5 --app KeyPath --foreground` | Scroll |
| `peekaboo app launch Safari --foreground` | Launch an app |
| `peekaboo window maximize --app Safari` | Window management |
| `peekaboo menu click --app TextEdit --path "File > Save"` | Menu interaction |

Peekaboo 4 delivers input in the background by default. Use `--foreground`
for key chords, `AXPress` and launching. Check Screen Recording and
Accessibility on the app bridge you are using. Use a fresh snapshot and
semantic labels to target controls. With Peekaboo 4.11.1, check for the typed
text in the selected window before retrying and treat a disabled menu item
as an unsuccessful action.

### KeyPath (Keyboard Control)
Trigger via URL scheme:
```bash
open "keypath://layer/vim"           # Switch layer
open "keypath://launch/Safari"       # Launch app
open "keypath://window/left"         # Snap window
open "keypath://fakekey/nav-mode/tap" # Trigger virtual key (asks first unless "Always Allow" was chosen)
```

### Composing Tools
```bash
# Example: AI-driven development workflow
poltergeist start                    # Optional for focused single-agent UI iteration
# ... make code changes ...
poltergeist wait keypath --json      # Check target state, then verify the running app
peekaboo see --app KeyPath --json   # Check UI state
open "keypath://layer/vim"           # Trigger keyboard action
peekaboo type "Hello world" --app TextEdit   # Type into an app
peekaboo press cmd+s --app TextEdit --foreground   # Save
```

**Recommended agent workflow when Poltergeist is useful:**
1. Confirm no other agents/worktrees are doing builds.
2. `poltergeist start` for focused Swift/UI iteration.
3. Make code edits.
4. Run `poltergeist wait keypath --json` and verify the deployed build.
5. Use Computer Use to verify the changed behavior in the app.
6. `poltergeist stop` before release work, runtime/service work, broad tests, or handing off.

See `docs/guides/llm-vision-ui-automation.md` for detailed architecture.

## Deep-Dive References

Load these on demand; do not treat them as required reading for every session.

| Topic | Doc |
|-------|-----|
| Release process | `docs/process/release-process.md` |
| Installer repair state matrix | `docs/process/installer-repair-state-matrix.md` |
| Help content writing | `docs/process/help-content-philosophy.md` |
| Pack dependency system | `docs/architecture/pack-dependency-system.md` |
| Overlay/mapper/gallery data flow | `docs/architecture/overlay-data-flow.md` |
| UI automation | `docs/guides/llm-vision-ui-automation.md` |
| Architecture guides | `docs/architecture/` |
| ADRs | `docs/adr/README.md` |
| Feature docs | `docs/features/` |

## Air UI iteration

Follow `docs/ITERATION_WORKFLOW.md` for small Air-focused changes. Use Help → Preview KeyPath Tour for non-mutating visual checks, the real tour for save integration checks, and verify both JSON and generated config after deleting test shortcuts. Record the installed binary hash and distinguish automated coverage from live verification.

## Review guidelines

For automated reviewers, including Codex and `claude-review`:

- Flag only blocking defects in the diff: wrong behavior, a crash, data loss, a
  security hole, or a failing build or test (P0/P1). Skip style, naming,
  documentation, missing-test wishes, and hypotheticals about configuration
  outside the diff.
- When a second path appears, check an equivalent request through the
  existing owner. Cite the input and conflicting outcomes or the violated
  invariant. A similar name or a missing checklist alone is not a defect.
- Do not repeat a point the diff already addresses in code or in a comment.
- If there is nothing blocking, leave no comment. Agents act on every review
  comment, so an "all good" or minor-notes comment costs a full review cycle.
