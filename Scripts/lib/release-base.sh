#!/bin/bash
# Which branch a release is cut from, for release.sh. Sourced, not run.
#
# A release is normally cut from master. A fix release for an older version is
# cut from a maintenance branch (KEYPATH_RELEASE_BASE=maint/1.6) so it does not
# carry master's newer work. Sparkle still reads appcast.xml from master, so
# master then gets only the signed appcast and the version, on a branch of its
# own. First used for 1.6.1 on 2026-12-27.

# release_base_guard BASE
# HEAD must be exactly the pushed base. For a maintenance base, master must
# not have changed the two files the appcast branch will copy onto it.
release_base_guard() {
    local base=$1 fork
    git fetch -q origin master "$base" || return 1
    if [ "$(git rev-parse HEAD)" != "$(git rev-parse "origin/$base")" ]; then
        echo "❌ HEAD is not origin/$base. Release from an up-to-date $base." >&2
        return 1
    fi
    [ "$base" = master ] && return 0
    fork=$(git merge-base HEAD origin/master) || return 1
    if ! git diff --quiet "$fork" origin/master -- appcast.xml Sources/KeyPathApp/Info.plist; then
        echo "❌ master changed appcast.xml or Info.plist since $base branched; a maintenance release would overwrite that." >&2
        return 1
    fi
}

# release_appcast_branch VERSION RELEASE_COMMIT
# Push release/v<VERSION>-appcast: origin/master plus the release commit's
# appcast.xml and Info.plist, and nothing else. Prints the branch name. Uses the
# branch that is there when an earlier run already pushed it.
release_appcast_branch() {
    local version=$1 commit=$2 branch worktree
    branch="release/v${version}-appcast"
    worktree=$(git ls-remote origin "refs/heads/$branch") || return 1
    if [ -n "$worktree" ]; then
        printf '%s\n' "$branch"
        return 0
    fi
    git branch -q -D "$branch" 2>/dev/null
    worktree=$(mktemp -d) || return 1
    git worktree add -q -b "$branch" "$worktree" origin/master || return 1
    git -C "$worktree" checkout -q "$commit" -- appcast.xml Sources/KeyPathApp/Info.plist &&
        git -C "$worktree" commit -q -m "chore: release ${version} (version bump and signed appcast)" &&
        git push -q origin "$branch"
    local status=$?
    git worktree remove --force "$worktree"
    [ "$status" -eq 0 ] || return "$status"
    printf '%s\n' "$branch"
}
