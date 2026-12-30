# Agent PR Invariants

What must be true at each phase boundary. The agent's job is to make these true and verify they are — the specific commands are implementation details.

## After Setup

- [ ] Working in an isolated worktree (not the user's checkout)
- [ ] Build succeeds from the worktree

## When a change affects a shared decision or write

- [ ] Before coding, identify the decision, its current owner and the callers
      that can reach the same effect. See the [ownership guide](../architecture/decision-ownership.md).
- [ ] In the PR, name the owner reused or moved, any path removed, and the
      test that would expose disagreement. For a temporary adapter, include
      its caller and the condition that removes it.
- [ ] Check the old route cannot silently return. Delete obsolete allowances
      and verify a bypass fails on the replacement API. Keep any intentional
      difference in the shared contract and test both outcomes.

For example, “Mapper and CLI use the same conflict decision for F. Only
Mapper supplied replacement consent. The CLI refused without writing.
The parity test checks both results and the follow-up F14 edit.”

## After Development

- [ ] `swift build` passes
- [ ] Focused tests and `./Scripts/pre-push-check.py` pass; `./Scripts/test-full.sh` too for engine, install or repair, runtime lifecycle and test-runner changes. GitHub runs the full suite for every code PR
- [ ] Branch is current with `origin/master` before the final local checks
      (`git rev-list --left-right --count origin/master...HEAD` reports `0`
      as the first number)
- [ ] Changes are committed with descriptive messages

## After Development — Documentation Check

- [ ] If the change adds or modifies user-visible behavior: a guide exists in `guides/` (or an existing guide is updated)
- [ ] If the change adds integration/automation surface: developer docs updated in `docs/`
- [ ] If the change touches installer, repair, helper, launchd, SMAppService, VirtualHID, or Kanata runtime readiness: the affected row in `docs/process/installer-repair-state-matrix.md` is named in the PR summary or test plan
- [ ] Update the relevant ownership contract when the decision moves.
      An internal change with no UX change needs no user guide.

## After Review Gate

- [ ] `./Scripts/review-gate.sh` run against the branch diff
- For a published Codex review include the exact commit trailer
  `KeyPath-Review: Codex` (e.g. `git commit --trailer "KeyPath-Review: Codex"`).
  The queue blocks a marked commit without a completed review. An unmarked
  commit uses Claude and cannot start a late Codex publication.

- [ ] For Codex, the maintainer published a passing `keypath/codex-review`
      status on this exact head for its merge base before creating the PR.
      Resolve findings and check the GitHub review job for either provider.
- [ ] If `./Scripts/review-gate.sh` exits 2, PR records `remote review gate
      selected` and GitHub `claude-review` passes before merge
- [ ] Do not report missing local review tools as a PR issue; exit 2 already
      means the remote review gate is selected
- [ ] All CONFIRMED and PLAUSIBLE findings addressed or explicitly justified

## After PR Creation

- [ ] Single squashed commit on the branch
- [ ] Branch pushed to origin
- [ ] PR exists on GitHub with summary and test plan
- [ ] PR branch is not behind `master` before waiting on CI/Claude
- [ ] Every open issue addressed by this work has `Fixes #NNN` in the PR body

## Required Status Checks

`master` requires both **`build-and-test`** and **`code-quality`** through the merge queue. `code-quality` enforces the swiftformat version pin and is gating (#649/#652). `ci.yml` runs on every PR, and those two jobs always run and report a real result. They pass only if the matching full job (`test-full`, `quality-full`) succeeded, or `classify-docs-only` succeeded and said docs-only (#650). GitHub counts a skipped check as passing, so never let a job with either name be skipped, and never report those names from a second workflow: that merged #1344 before its tests ran.

## After Babysitting

- [ ] All CI checks green
- [ ] Zero unaddressed review comments
- [ ] No merge conflicts with master
- [ ] Merge queue checks the combined revision against current `master`
- [ ] PR is within requested scope and the user has placed no hold on merging

## After Merge — The Completion Gate

All of these must be true before the agent reports "done." If any fails, fix it before proceeding.

```
PR state == MERGED
local master SHA == origin/master SHA
running app verified against merged master (one signed local deployment per batch)
issues marked Fixes == CLOSED
no worktrees left for this branch
```

In parallel batches, each implementer hands off the tested commit and reports deployment as pending. The lead verifies that the installed revision includes every merged PR in the batch and lists them in the completion report.

The agent must verify each assertion, not assume prior steps succeeded. A single verification block at the end catches everything — skipped steps, failed pushes, stale deploys.

## Why Invariants Over Checklists

Agents lose context in long conversations. A 23-step checklist works when followed perfectly but fails silently when step 20 is skipped. Invariants are self-healing: the verification gate at the end catches any gap regardless of how the agent got there.

The procedural workflow (`agent-pr-workflow.md`) is still useful as a reference for the *typical* path through these phases. But the invariants are what matter — they define "done" unambiguously.

## Non-Negotiable Rules

- **Use the standing authorization in [AGENTS.md](../../AGENTS.md#pr-workflow--git-safety).** Merge reviewed, passing KeyPath work and deploy locally without further confirmation. Honor explicit holds. Public releases need a separate request.
- **The running app must match merged master.** This is the #1 cause of "lost work."
- **Never force-push to master.**
- **Always link and verify issues.**
- **Clean up worktrees.** No orphaned branches or directories.
