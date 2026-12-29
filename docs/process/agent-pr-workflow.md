# Agent PR Workflow

End-to-end process for shepherding code from initial request through to a clean master. Every agent working on code changes must follow this workflow. The goal is zero lost work and a clean repo state at every stage.

## Phase 1: Setup

1. **Enter a worktree** — isolates your work from the user's working copy and other parallel agents. Verify you're in the worktree before editing files.
2. **Initialize submodules** if needed — worktrees don't automatically check out submodules. Run `git submodule update --init --recursive` before building.

## Phase 2: Development

3. **Do the work** — edit code, iterate with the user.
4. **Build and narrow-test while iterating** — use `swift build` plus the smallest relevant lane. Start with `./Scripts/test-fast.sh --changed`; use `./Scripts/test-fast.sh <area>` for known areas (`rules`, `ui`, `installer`, `config`, `layout`, `packs`, `tcp`, etc.) or `TEST_FILTER=SomeTests ./Scripts/run-tests-safe.sh` for a single suite. Run `./Scripts/quick-deploy.sh` only when you need installed app behavior.
   For installer, repair, helper, launchd, SMAppService, VirtualHID, or Kanata
   runtime readiness changes, name the affected row in
   `docs/process/installer-repair-state-matrix.md` and cover it with planner
   and postcondition/router tests.
5. **Freshen before expensive gates** — before the final local checks, fetch `origin/master` and make sure the branch is current:

   ```bash
   git fetch origin master
   git rev-list --left-right --count origin/master...HEAD
   ```

   The first number must be `0`. If it is not, rebase or merge `origin/master`, resolve conflicts, then run the final checks on the updated branch. This prevents wasting local runs, CI, and Claude review on a branch GitHub will later mark as behind.
6. **Run the local checks** — run the focused tests for your change, then `./Scripts/pre-push-check.py`. GitHub runs the full suite on the PR and again in the merge queue. Run `./Scripts/test-full.sh` once yourself first when the change touches the engine or host bridge, install or repair, the runtime lifecycle, or the test runner and shared test support. Never commit code that breaks tests.
7. **Commit** — commit frequently as you work. Use descriptive messages. Include `Co-Authored-By` tag.

## Phase 2.5: Review Gate

- For a published Codex review include the exact commit trailer
  `KeyPath-Review: Codex` (e.g. `git commit --trailer "KeyPath-Review: Codex"`).
  The queue blocks a marked commit without a completed review. An unmarked
  commit uses Claude and cannot start a late Codex publication.

Claude remains the default. Codex is an approved alternative. For Codex,
squash first, run the pre-push checks, push the clean branch, and run
`./Scripts/review-gate.sh --codex --publish` before creating the PR.
The maintainer account records pending and then success or failure for
the reviewed SHA. GitHub accepts success only from malpern (user ID 290917)
for that head and merge base. Without a trailer or any Codex status GitHub uses Claude.
Each SHA admits one published attempt. The gate temporarily reserves
`refs/keypath-reviews/<SHA>` on GitHub outside branches and release tags.
It removes its reservation on exit. A concurrent invocation must stop. A failed, duplicate or unfinished
attempt blocks approval. Fix findings in a new commit and verify the current
status as well as the review job before merging. GitHub does not rerun the
PR workflow on later status events. The required build-and-test job checks
every queued head again at the end. Both workflows pin the validator by Git
blob ID. When changing it, update both pins with the new reviewed blob ID. For an interrupted run use a new SHA,
never override the existing status. After a change,
repeat the checks on any changed commit, and rerun the GitHub review job
if it ran before publication. Never use the other reviewer to dismiss a
finding. For local-only use, omit `--publish`. Neither path changes the
build, quality or queue requirements.

6b. **Run `./Scripts/review-gate.sh`** — before creating the PR, run the
review gate against the branch diff. If local review tooling is available, the
script runs it over the branch's commits, uncommitted changes and untracked
files. The Claude CLI runs without session persistence so reviews do not
appear as new chats on import. The script returns 0 only when the review's `REVIEW-VERDICT` line says PASS
(a CONFIRMED finding, a failed run or a missing verdict is exit 1). If local review tooling is
unavailable, exit 2 is the expected remote-review path: record `remote review
gate selected` in the PR and do not merge until the GitHub `claude-review`
check passes. Do not report missing local review tools as a PR issue; that is
already represented by `remote review gate selected`. Address all CONFIRMED
and PLAUSIBLE findings before proceeding.

## Phase 3: PR Creation

8. **Squash commits** — after the freshness check above, `git reset --soft origin/master && git commit` with a comprehensive message covering all changes.
9. **Push the branch** — `git push -u origin <branch-name>`.
10. **Link issues** — check if any open GitHub issues are addressed by this work (`gh issue list --state open`). Include `Fixes #NNN` in the PR body for each one so GitHub auto-closes them on merge.
11. **Create the PR** — `gh pr create` with a summary, `Fixes` references, and test plan. Return the URL to the user.

## Phase 4: Babysit the PR

12. **Confirm PR freshness before watching CI** — immediately after opening or pushing the PR, run the same freshness check against `origin/master`. If the branch is already behind, update it before waiting on CI/Claude so those expensive checks run once on the mergeable branch.
13. **Wait for CI** — poll `gh pr checks <number>` until all checks complete. Don't guess — wait for actual results.
14. **Address review comments** — read `gh api repos/owner/repo/pulls/<number>/comments`, fix each issue, amend the commit, force-push.
15. **Resolve conflicts or behind state** — if master has moved ahead, `git fetch origin master && git rebase origin/master` (or merge if preserving branch topology matters), resolve conflicts, push, and restart the CI wait. Do this before a second CI/Claude wait, not after.
16. **Re-check CI** — after any push, wait for all checks to go green again.
17. **Repeat 12-16** until all checks pass and no unaddressed review comments remain.

### Velocity — risk-tier the babysit (don't poll when you don't need to)

Most PR clock-time is latency, not rigor. Cut the latency without dropping any gate:

- **Risk-tier the merge.** *Mechanical / low-logic* PRs (formatting, dead-code removal with a green suite, docs, config-only) — once local build + full test + lint pass, push and `gh pr merge <n> --auto --squash`, then move on instead of sitting in a poll loop. *Logic / hot-path* PRs (runtime behavior, lifecycle, concurrency, FFI/syscalls, anything subtle) — keep the full manual babysit **and read every review comment**. **Never auto-merge a logic/hot-path PR:** review tools post real bugs as **non-blocking comments while the check still goes green** (e.g. an EPERM liveness bug that the `claude-review` check passed but a Codex comment caught — auto-merge would have shipped it).
- **Parallelize independent PRs.** Open non-conflicting PRs together, let their CI overlap, merge each when green — don't run them strictly serially.
- **Front-load review.** For substantive PRs, run `./Scripts/review-gate.sh`
  before opening, with a runtime-reality lens ("what does this call actually
  return in the real root/unprivileged deployment?"). If local review tooling is
  unavailable, `remote review gate selected` is the explicit gate state; the PR
  must wait for GitHub `claude-review`.
- **Keep the release path out of feature iteration.** Avoid notarized/release-candidate builds until after merge unless the branch specifically changes signing, notarization, Gatekeeper, Sparkle, or installer behavior.

## Phase 5: Merge

18. **Check scope.** Requested KeyPath development includes permission to merge and deploy locally. Respect explicit review-only instructions or holds.
19. **Verify the PR.** Check the latest head, CI, review findings and conflicts. Resolve real conflicts. Let the merge queue check the combined revision.
20. **Queue the merge.** Run `gh pr merge <number> --auto --merge` after checks and review pass. Monitor through completion. Never override branch protections.
21. **Verify the merge** — `gh pr view <number> --json state` should show `"state": "MERGED"`.
22. **Verify issues closed** — for each `Fixes #NNN` reference, confirm the issue is now closed: `gh issue view <number> --json state`.

## Phase 5.5: Publish Documentation

If the PR added or changed files in `guides/`:

22b. **Copy guides to gh-pages** — use the gh-pages worktree at `.worktrees/gh-pages` (or `Scripts/publish-guides.sh`). Copy new/changed `guides/*.md` files, update `docs.md` if new guides need links in the landing page.
22c. **Push gh-pages** — `cd .worktrees/gh-pages && git add -A && git commit -m "Publish <guide names>" && git push origin gh-pages`, then `gh workflow run keypath-docs.yml -R malpern/malpern.github.io` to rebuild the public address. `publish-guides.sh` does both.

## Phase 6: Cleanup

23. **Exit the worktree** — `ExitWorktree` with `action: "remove"` and `discard_changes: true` (safe because all work is merged). This deletes the worktree directory and branch.
24. **Pull master** — `git fetch --prune origin && git pull --ff-only origin master` from the intended master worktree. Verify it fast-forwards to include your merged PR. If another worktree owns `master`, do the pull and deploy from that worktree.
25. **Deploy from master.** For internal development, run `build-slot -- env KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=full ./Scripts/quick-deploy.sh` once per batch from clean, updated master. Verify the installed revision, Developer ID signature and runtime. Use the signed, notarized release-candidate workflow for release testing.
26. **Confirm to the user** — state explicitly: PR merged, issues closed, master pulled, deployed, worktree cleaned up.

## What Can Go Wrong

| Symptom | Cause | Prevention |
|---------|-------|------------|
| Work "disappears" after merge | Merged to GitHub but never pulled to local master, or deployed from worktree not master | Always do Phase 6 steps 24-25 |
| `gh pr merge` reports a local worktree error | The PR merged on GitHub, then `gh` tried to switch/delete a branch owned by another worktree | Verify `gh pr view <number> --json state,mergeCommit`, fetch/prune, then pull/deploy from the master worktree |
| Issues stay open after merge | PR body didn't include `Fixes #NNN` keywords | Step 10: link issues before creating the PR |
| CI/Claude run twice for the same PR | Branch was behind `master` when the PR was opened or watched | Run the freshness check before the full local gate, before opening the PR, and again before waiting on CI |
| PR shows conflicts after merge | Another PR merged first, moving master ahead | Resolve conflicts before merging (step 15) |
| CI passes but app is broken | Tests don't cover the feature; only tested in worktree | Deploy from master (step 25) and have user verify |
| Worktree left behind | Agent exited without cleanup | Always exit worktree on completion |
| Stale build running | Deployed from worktree during dev, never redeployed from master | Step 25 is mandatory, not optional |
| Amending a commit after merge | Force-push after squash-merge creates a diverged branch | Never push after merge — go straight to cleanup |

## Non-Negotiable Rules

- **Merge and deploy locally under [standing authorization](../../AGENTS.md#pr-workflow--git-safety).** Public releases and update publication require a separate request.
- **Deploy from master unless the user directs otherwise.** This is the #1 cause of "lost work" — the code is in GitHub but the local app is running old code.
- **Never leave a worktree behind.** Clean up on completion or abandonment.
- **Never force-push to master.** Only force-push to feature branches during PR iteration.
- **Always verify CI after every push.** Don't assume a previous green carries forward.
- **Always link issues.** If the work addresses an open issue, the PR must include `Fixes #NNN` so it auto-closes on merge.
