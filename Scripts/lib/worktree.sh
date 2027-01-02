#!/bin/bash
# Print the folder that has a branch checked out, or nothing. It reads the whole
# list: stopping early breaks git's pipe, and with pipefail and enough worktrees
# that ended the release scripts without a message (January 1, 2027).
kp_worktree_for_branch() {
    git worktree list --porcelain | awk -v target="refs/heads/$1" '
        /^worktree / { path=substr($0, 10) }
        /^branch / && $2 == target && !found { print path; found=1 }
    '
}
