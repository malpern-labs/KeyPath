#!/bin/bash
# Publish guides from master to the gh-pages branch.
# Copies guide Markdown, the getting-started and migration pages, the docs
# landing page, and shared help images.
# Every publish keeps those three surfaces in sync from a clean source checkout.
#
# Usage:
#   ./Scripts/publish-guides.sh              # publish all guides
#   ./Scripts/publish-guides.sh cli.md       # publish specific guide(s)
#   ./Scripts/publish-guides.sh --offline-feed  # also replace this version's
#                                            # downloadable Help (releases only)
#
# Installed apps download the offline feed for their exact version, so guides
# describing unreleased behavior must not reach it. Only build-and-sign.sh, which
# publishes a release, passes --offline-feed.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GHPAGES_WORKTREE="$REPO_ROOT/.worktrees/gh-pages"

OFFLINE_FEED=0
if [ "${1:-}" = "--offline-feed" ]; then
    OFFLINE_FEED=1
    shift
fi

# malpern.github.io/KeyPath, the address the app opens, is rebuilt from gh-pages
# by this repository's workflow. Its schedule can lag by hours.
SITE_REPO=malpern/malpern.github.io
SITE_WORKFLOW=keypath-docs.yml

# Pages outside guides/ that the site also serves. Like guides/, the copy is
# additive: a page deleted or renamed on master must also be removed from
# gh-pages in the publication commit.
SITE_PAGE_DIRS=(getting-started migration)

BANNER=Sources/KeyPathAppKit/Resources/header-banner.png
PUBLISH_PATHS=(docs.md images/help "$BANNER" "${SITE_PAGE_DIRS[@]}")
if [ $# -gt 0 ]; then
    for guide in "$@"; do
        PUBLISH_PATHS+=("guides/$guide")
    done
else
    PUBLISH_PATHS+=(guides)
fi

if ! git -C "$REPO_ROOT" diff --quiet -- "${PUBLISH_PATHS[@]}" ||
    ! git -C "$REPO_ROOT" diff --cached --quiet -- "${PUBLISH_PATHS[@]}" ||
    [ -n "$(git -C "$REPO_ROOT" ls-files --others --exclude-standard -- "${PUBLISH_PATHS[@]}")" ]; then
    echo "❌ Refusing to publish uncommitted guide, navigation, or artwork changes"
    exit 1
fi

if [ ! -d "$GHPAGES_WORKTREE" ]; then
    echo "Creating gh-pages worktree..."
    git worktree add "$GHPAGES_WORKTREE" gh-pages
fi

cd "$GHPAGES_WORKTREE"
git pull origin gh-pages --ff-only 2>/dev/null || true

if [ $# -gt 0 ]; then
    # Publish specific guides
    for guide in "$@"; do
        src="$REPO_ROOT/guides/$guide"
        if [ -f "$src" ]; then
            cp "$src" "$GHPAGES_WORKTREE/guides/$guide"
            echo "  copied guides/$guide"
        else
            echo "  ⚠️  guides/$guide not found on master"
        fi
    done
else
    # Publish all guides
    for src in "$REPO_ROOT"/guides/*.md; do
        name=$(basename "$src")
        cp "$src" "$GHPAGES_WORKTREE/guides/$name"
    done
    echo "  copied all guides/*.md"
fi

for dir in "${SITE_PAGE_DIRS[@]}"; do
    mkdir -p "$GHPAGES_WORKTREE/$dir"
    cp "$REPO_ROOT/$dir/"*.md "$GHPAGES_WORKTREE/$dir/"
done
echo "  copied ${SITE_PAGE_DIRS[*]}"

# Keep landing-page navigation and guide artwork in the same publish.
cp "$REPO_ROOT/docs.md" "$GHPAGES_WORKTREE/docs.md"
mkdir -p "$GHPAGES_WORKTREE/images/help"
# Keep this additive: gh-pages also contains site-only media that is not present
# on master. Remove retired source images explicitly in the publication commit.
cp -R "$REPO_ROOT/images/help/." "$GHPAGES_WORKTREE/images/help/"
# The in-app Help landing page also loads this banner from its SwiftPM bundle.
cp "$REPO_ROOT/$BANNER" "$GHPAGES_WORKTREE/images/help/"
echo "  synced docs.md and images/help/"

# Always build the offline guides: this fails on missing images and broken links.
if [ "$OFFLINE_FEED" = 1 ]; then
    python3 "$REPO_ROOT/Scripts/build-offline-help.py" \
        --output "$REPO_ROOT/.build/offline-help/OfflineHelp" \
        --publish-root "$GHPAGES_WORKTREE/offline-help"
else
    python3 "$REPO_ROOT/Scripts/build-offline-help.py" \
        --output "$REPO_ROOT/.build/offline-help/OfflineHelp"
    echo "  left the downloadable offline Help unchanged (--offline-feed replaces it)"
fi

# Check for changes
if git diff --quiet && git diff --cached --quiet && [ -z "$(git ls-files --others --exclude-standard)" ]; then
    echo "✅ No changes to publish"
    exit 0
fi

git add guides/ docs.md images/help/ offline-help/ "${SITE_PAGE_DIRS[@]}"
CHANGED=$(git diff --cached --name-only | wc -l | tr -d ' ')
git commit -m "Publish $CHANGED file(s) from master $(git -C "$REPO_ROOT" rev-parse --short HEAD)"
git push origin gh-pages
echo "✅ Published to gh-pages"

# The push already succeeded, so a failure here only delays the public address.
if gh workflow run "$SITE_WORKFLOW" -R "$SITE_REPO"; then
    echo "✅ Started the malpern.github.io/KeyPath rebuild (about two minutes)"
else
    echo "⚠️  Could not start the public site rebuild. Run it by hand:"
    echo "   gh workflow run $SITE_WORKFLOW -R $SITE_REPO"
fi
