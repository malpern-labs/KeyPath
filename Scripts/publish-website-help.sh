#!/bin/bash
# Publish the app's Help to keypath-app.com, including the feed that released
# apps download. For a notarized build that is installed, or a release going out.
# --only-offline-feed leaves the guides alone and replaces just the Help that this
# version of the app downloads. SKIP_WEBSITE=1 leaves the website alone.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
# A release says where the branch is checked out. Otherwise only the checkout that has
# it here publishes, so a local build in another worktree leaves the website alone.
GHPAGES_DIR="${KEYPATH_GHPAGES_WORKTREE:-$SCRIPT_DIR/../.worktrees/gh-pages}"

if [ "${SKIP_WEBSITE:-0}" = "1" ]; then
    echo "⏭️  Skipping website publish (SKIP_WEBSITE=1)"
    exit 0
fi
if [ ! -d "$GHPAGES_DIR" ]; then
    [ -n "${KEYPATH_GHPAGES_WORKTREE:-}" ] || exit 0
    echo "❌ No gh-pages checkout at $GHPAGES_DIR" >&2
    exit 1
fi

echo ""
echo "🌐 Publishing help content to website..."
"$SCRIPT_DIR/publish-guides.sh" "${1:---offline-feed}"

echo ""
echo "🌐 Committing and pushing gh-pages..."
cd "$GHPAGES_DIR"
if git diff --quiet && git diff --cached --quiet; then
    echo "   No website changes to commit"
else
    git add -A
    git commit -m "Sync help docs from app ($(date '+%Y-%m-%d'))"
    git push origin gh-pages
    echo "   ✅ Website published"
fi
