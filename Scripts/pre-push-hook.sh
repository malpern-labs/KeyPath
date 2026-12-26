#!/bin/bash
# Pre-push hook for KeyPath. Runs the quick checks and blocks the push if one fails.
# GitHub runs the full test suite on the PR and again in the merge queue.

cd "$(git rev-parse --show-toplevel)" || exit 1

if [ -t 0 ]; then
    PUSH_UPDATES=""
else
    PUSH_UPDATES=$(cat)
fi
if [ -n "$PUSH_UPDATES" ] && ! printf '%s\n' "$PUSH_UPDATES" | awk '$2 !~ /^0+$/ { found=1 } END { exit !found }'; then
    echo "🧹 Branch deletion push detected; skipping pre-push checks."
    exit 0
fi

exec python3 -B Scripts/pre-push-check.py
