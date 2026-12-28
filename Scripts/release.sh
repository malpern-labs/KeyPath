#!/bin/bash
set -euo pipefail

# KeyPath Release Script
# Creates a release build and prepares it for GitHub release
#
# Usage:
#   ./Scripts/release.sh                    # Uses current version from Info.plist
#   ./Scripts/release.sh 1.2.0              # Bumps to specified version first
#   ./Scripts/release.sh --dry-run          # Show what would happen without doing it
#   ./Scripts/release.sh --dry-run 1.2.0    # Dry run with version bump
#   ./Scripts/release.sh --refresh-keyboard-data
#   ./Scripts/release.sh --no-doctor        # Skip release-doctor preflight

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
REPO_ROOT="${SCRIPT_DIR%/Scripts}"
source "$SCRIPT_DIR/lib/xcode.sh"
source "$SCRIPT_DIR/lib/public-site.sh"
# Recording snapshots takes minutes and leaves changed test pictures that no
# release publishes. SKIP_SNAPSHOTS=0 records them anyway.
export SKIP_SNAPSHOTS="${SKIP_SNAPSHOTS:-1}"
INFO_PLIST="$REPO_ROOT/Sources/KeyPathApp/Info.plist"

# Lab-only build overrides (build-and-sign.sh) must never reach a release.
if [[ -n "${KEYPATH_LAB_SPARKLE_FEED_URL:-}${KEYPATH_LAB_BUNDLE_VERSION:-}" ]]; then
    echo "❌ KEYPATH_LAB_SPARKLE_FEED_URL / KEYPATH_LAB_BUNDLE_VERSION are set; unset them to release." >&2
    exit 1
fi

DRY_RUN=false
SKIP_NOTARIZE=false
REFRESH_KEYBOARD_DATA=false
RUN_DOCTOR=true
NEW_VERSION=""
TEMP_GHPAGES_WORKTREE=""
RELEASE_WORKTREE=""
RELEASE_PUSHED=false
RELEASE_CREATED=false
RELEASE_PR_URL=""

cleanup() {
    local status=$?
    if [ -n "$TEMP_GHPAGES_WORKTREE" ]; then
        git worktree remove "$TEMP_GHPAGES_WORKTREE" 2>/dev/null || true
    fi
    if [ -n "$RELEASE_WORKTREE" ] && [ -d "$RELEASE_WORKTREE" ]; then
        git worktree remove --force "$RELEASE_WORKTREE" 2>/dev/null || true
    fi
    if [ "$status" -ne 0 ] && [ "$RELEASE_PUSHED" = false ] && [ "$RELEASE_CREATED" = true ]; then
        # Nothing reached GitHub yet: drop the local branch and tag so a rerun starts clean.
        git branch -D "$RELEASE_BRANCH" >/dev/null 2>&1 || true
        git tag -d "v${VERSION}" >/dev/null 2>&1 || true
    fi
    if [ "$status" -ne 0 ] && [ "$RELEASE_PUSHED" = true ] && [ -z "$RELEASE_PR_URL" ]; then
        echo "" >&2
        echo "❌ The release stopped after v${VERSION} and release/v${VERSION} were pushed." >&2
        echo "   Finish by hand: gh release create v${VERSION} <zip> <dmg> --verify-tag, then" >&2
        echo "   gh pr create --base master --head release/v${VERSION} and gh pr merge --auto --merge." >&2
        echo "   Or start over: git push origin :refs/tags/v${VERSION} :refs/heads/release/v${VERSION}" >&2
        echo "   and git tag -d v${VERSION}; git branch -D release/v${VERSION}" >&2
    fi
}
trap cleanup EXIT

find_worktree_for_branch() {
    local branch_name=$1
    git worktree list --porcelain | awk -v target="refs/heads/${branch_name}" '
        /^worktree / { path=substr($0, 10) }
        /^branch / {
            if ($2 == target) {
                print path
                exit
            }
        }
    '
}

usage() {
    echo "Usage: $0 [--dry-run] [--no-doctor] [--refresh-keyboard-data] [--skip-notarize dry-run only] [X.Y.Z[-prerelease]]"
}

# Parse arguments
for arg in "$@"; do
    case $arg in
        --dry-run)
            DRY_RUN=true
            ;;
        --skip-notarize)
            SKIP_NOTARIZE=true
            ;;
        --no-doctor)
            RUN_DOCTOR=false
            ;;
        --refresh-keyboard-data)
            REFRESH_KEYBOARD_DATA=true
            ;;
        *)
            if [[ $arg =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$ ]]; then
                NEW_VERSION="$arg"
            else
                echo "❌ Invalid argument: $arg"
                usage
                exit 1
            fi
            ;;
    esac
done

cd "$REPO_ROOT"

echo "🚀 KeyPath Release Script"
echo "========================="
echo ""

if [ "$SKIP_NOTARIZE" = true ] && [ "$DRY_RUN" = false ]; then
    echo "❌ ERROR: release.sh publishes public artifacts and must notarize them."
    echo "   Use ./build.sh or ./Scripts/release-candidate.sh for local unnotarized testing."
    exit 1
fi

# Get current version and monotonically increasing Sparkle build number.
CURRENT_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST" 2>/dev/null || echo "0.0.0")
CURRENT_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST" 2>/dev/null || echo "0")
echo "📌 Current version: $CURRENT_VERSION (build $CURRENT_BUILD)"

# Before anything changes the tree (the version bump below). A dry run changes
# nothing, so it does not need the confirmation. The doctor can be skipped for
# script debugging; these checks cannot.
if [ "$DRY_RUN" = false ]; then
    keypath_use_selected_xcode
    release_xcode_version="$(keypath_xcode_version "$DEVELOPER_DIR" || true)"
    release_xcode_build="$(keypath_xcode_build "$DEVELOPER_DIR" || true)"
    if keypath_xcode_looks_beta "$DEVELOPER_DIR" "$release_xcode_version"; then
        echo "❌ Selected Xcode looks like a beta; select a released Xcode before shipping" >&2
        exit 1
    fi
    if ! keypath_xcode_confirmed "$release_xcode_build"; then
        echo "❌ Confirm Xcode ${release_xcode_version:-unknown} (${release_xcode_build:-unknown}) is a released Xcode: rerun with KEYPATH_CONFIRM_XCODE=${release_xcode_build:-<build>}" >&2
        exit 1
    fi
fi

# Public builds leave held rules out, so the notes and guides must not promise one.
# Runs with --no-doctor and in a dry run too.
python3 "$SCRIPT_DIR/check-held-rules.py"

# Captured before the version bump below, so only edits made outside this
# script trigger the uncommitted-changes prompt.
UNCOMMITTED_BEFORE_BUMP=$(git status --short --untracked-files=no 2>/dev/null)

# Bump version if specified
if [ -n "$NEW_VERSION" ]; then
    RELEASE_BUILD_NUMBER="${KEYPATH_RELEASE_BUILD_NUMBER:-}"
    if [ -z "$RELEASE_BUILD_NUMBER" ]; then
        if [[ "$CURRENT_BUILD" =~ ^[0-9]+$ ]]; then
            RELEASE_BUILD_NUMBER=$((CURRENT_BUILD + 1))
        else
            echo "❌ Current CFBundleVersion is not numeric: $CURRENT_BUILD" >&2
            echo "   Set KEYPATH_RELEASE_BUILD_NUMBER to the next numeric build." >&2
            exit 1
        fi
    fi
    if [[ ! "$RELEASE_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
        echo "❌ KEYPATH_RELEASE_BUILD_NUMBER must be numeric: $RELEASE_BUILD_NUMBER" >&2
        exit 1
    fi

    echo "📝 Bumping version to: $NEW_VERSION (build $RELEASE_BUILD_NUMBER)"
    
    if [ "$DRY_RUN" = true ]; then
        echo "   [DRY RUN] Would update Info.plist"
    else
        # Edit the two values in place: PlistBuddy rewrites the whole file,
        # reordering keys and dropping its comments.
        python3 - "$INFO_PLIST" "$NEW_VERSION" "$RELEASE_BUILD_NUMBER" <<'PLIST_BUMP'
import re, sys
path, version, build = sys.argv[1:]
text = open(path).read()
for key, value in (("CFBundleShortVersionString", version), ("CFBundleVersion", build)):
    text, n = re.subn(r"(<key>%s</key>\s*<string>)[^<]*(</string>)" % key, r"\g<1>%s\g<2>" % value, text)
    if n != 1:
        sys.exit("could not set %s in %s" % (key, path))
open(path, "w").write(text)
PLIST_BUMP
        echo "   ✅ Updated Info.plist"
    fi
    
    VERSION="$NEW_VERSION"
else
    VERSION="$CURRENT_VERSION"
    RELEASE_BUILD_NUMBER="$CURRENT_BUILD"
fi

echo ""
echo "🎯 Release version: $VERSION"
echo "🔢 Sparkle build: $RELEASE_BUILD_NUMBER"
if [ "$SKIP_NOTARIZE" = true ]; then
    echo "⚠️  Notarization: skipped (--skip-notarize dry-run only)"
fi
if [ "$REFRESH_KEYBOARD_DATA" = true ]; then
    echo "🗂️  Keyboard data: refresh before build"
fi
echo ""

# Check for uncommitted changes made before this script ran
if [ -n "$UNCOMMITTED_BEFORE_BUMP" ]; then
    echo "⚠️  Warning: You have uncommitted changes"
    echo "$UNCOMMITTED_BEFORE_BUMP"
    echo ""
    
    # The tag holds only committed source plus the release commit, so a build
    # with other edits would not match the tagged source.
    if [ "$DRY_RUN" = false ]; then
        echo "❌ Commit or stash these changes before releasing." >&2
        git checkout -q -- "$INFO_PLIST"
        exit 1
    fi
fi

if [ "$DRY_RUN" = true ]; then
    echo "🔍 [DRY RUN] Would perform the following steps:"
    echo ""
    STEP=1
    if [ "$RUN_DOCTOR" = true ]; then
        echo "   ${STEP}. Run release-doctor ship preflight"
        STEP=$((STEP + 1))
    fi
    if [ "$REFRESH_KEYBOARD_DATA" = true ]; then
        echo "   ${STEP}. Refresh keyboard detection data"
        STEP=$((STEP + 1))
    fi
    echo "   ${STEP}. Run the picture tests"
    STEP=$((STEP + 1))
    if [ "$SKIP_NOTARIZE" = true ]; then
        echo "   ${STEP}. Build/sign KeyPath without notarization (dry-run only)"
    else
        echo "   ${STEP}. Build, sign, notarize, and staple KeyPath"
    fi
    STEP=$((STEP + 1))
    echo "   ${STEP}. Create Sparkle archive: dist/sparkle/KeyPath-${VERSION}.zip"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Create DMG: dist/sparkle/KeyPath-${VERSION}.dmg"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Generate and verify the signed Sparkle appcast"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Try the installed build with the test keyboard"
    STEP=$((STEP + 1))
    echo ""
    echo "   Then you would:"
    echo "   ${STEP}. Commit the version bump and signed appcast on release/v${VERSION}"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Tag that commit v${VERSION} and push the branch and tag"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Create GitHub Release with the CHANGELOG notes and upload ZIP + DMG"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Open the release PR to master, set to auto-merge"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Update and push gh-pages download links"
    STEP=$((STEP + 1))
    echo "   ${STEP}. Update and push Homebrew cask if the local tap is installed"
    echo ""
    exit 0
fi

if [ "$RUN_DOCTOR" = true ] && [ "${SKIP_RELEASE_DOCTOR:-0}" != "1" ]; then
    echo "🩺 Running release preflight..."
    ./Scripts/release-doctor.sh --ship
fi

if [ "$REFRESH_KEYBOARD_DATA" = true ]; then
    echo "🗂️ Refreshing keyboard detection data..."
    chmod +x ./Scripts/refresh-keyboard-detection-data.sh
    ./Scripts/refresh-keyboard-detection-data.sh
fi

# The release commit and its tag are built on HEAD, so HEAD must be exactly
# the pushed base: no other branch, no unpushed commits. See lib/release-base.sh.
RELEASE_BASE="${KEYPATH_RELEASE_BASE:-master}"
# shellcheck source=Scripts/lib/release-base.sh
source "$SCRIPT_DIR/lib/release-base.sh"
if ! release_base_guard "$RELEASE_BASE"; then
    git checkout -q -- "$INFO_PLIST"
    exit 1
fi
if [ "$RELEASE_BASE" != master ]; then
    # An older line must not replace the newer build installed on this Mac.
    export SKIP_DEPLOY="${SKIP_DEPLOY:-1}"
    # So this command cannot try that build, and somebody has to say who did.
    if [ -z "${KEYPATH_RELEASE_TRIED_ON:-}" ]; then
        echo "❌ A release from $RELEASE_BASE is not installed on this Mac, so this command cannot try it." >&2
        echo "   Build the same commit with Scripts/release-candidate.sh, install it where it may replace" >&2
        echo "   KeyPath (a lab VM) and type on it. Then run this again with" >&2
        echo "   KEYPATH_RELEASE_TRIED_ON=\"where, and what you tried\"." >&2
        git checkout -q -- "$INFO_PLIST"
        exit 1
    fi
    echo "⚠️  This command does not try the build. Tried elsewhere: $KEYPATH_RELEASE_TRIED_ON"
fi

# Also run with --no-doctor: nothing else checks the pictures before a release.
if ! ./Scripts/release-picture-tests.sh; then
    git checkout -q -- "$INFO_PLIST"
    exit 1
fi

# Build the release
echo "🔨 Building release..."
if [ "$SKIP_NOTARIZE" = true ]; then
    SKIP_NOTARIZE=1 ./build.sh
else
    ./build.sh
fi

# Check that Sparkle archive was created
SPARKLE_ZIP="dist/sparkle/KeyPath-${VERSION}.zip"
if [ ! -f "$SPARKLE_ZIP" ]; then
    echo "❌ ERROR: Sparkle archive not found: $SPARKLE_ZIP"
    exit 1
fi

SPARKLE_DMG="dist/sparkle/KeyPath-${VERSION}.dmg"
SPARKLE_APPCAST="dist/sparkle/appcast.xml"

if [ ! -f "$SPARKLE_APPCAST" ]; then
    echo "❌ ERROR: Signed Sparkle appcast not found: $SPARKLE_APPCAST"
    exit 1
fi

echo ""
echo "✅ Release build complete!"
echo ""
echo "📦 Artifacts:"
echo "   • dist/KeyPath.app"
echo "   • $SPARKLE_ZIP"
echo "   • $SPARKLE_DMG"
echo "   • $SPARKLE_APPCAST"
echo ""

# The build is installed on this Mac now. Nothing below may publish a build
# that nobody has typed on. Also run with --no-doctor.
if [ "$RELEASE_BASE" = master ] && ! ./Scripts/release-installed-checks.sh dist/KeyPath.app; then
    echo "   Nothing was published. This Mac now runs the build that failed." >&2
    git checkout -q -- "$INFO_PLIST"
    exit 1
fi

# --- Automated release steps ---

RELEASE_BRANCH="release/v${VERSION}"
for existing in "refs/tags/v${VERSION}" "refs/heads/${RELEASE_BRANCH}"; do
    if git rev-parse -q --verify "$existing" >/dev/null; then
        echo "❌ ${existing#refs/*/} already exists. Delete it or bump the version." >&2
        exit 1
    fi
done

echo "📝 Committing the version bump and signed appcast on ${RELEASE_BRANCH}..."
# The tag points at this commit, so the published source carries its own version.
RELEASE_WORKTREE=$(mktemp -d)
RELEASE_CREATED=true
git worktree add -q -b "$RELEASE_BRANCH" "$RELEASE_WORKTREE" HEAD
ditto "$SPARKLE_APPCAST" "$RELEASE_WORKTREE/appcast.xml"
ditto "$INFO_PLIST" "$RELEASE_WORKTREE/Sources/KeyPathApp/Info.plist"
git checkout -q -- "$INFO_PLIST"
git -C "$RELEASE_WORKTREE" add appcast.xml Sources/KeyPathApp/Info.plist
git -C "$RELEASE_WORKTREE" commit -q -m "chore: release ${VERSION} (version bump and signed appcast)"
RELEASE_COMMIT=$(git -C "$RELEASE_WORKTREE" rev-parse HEAD)
git worktree remove --force "$RELEASE_WORKTREE"
RELEASE_WORKTREE=""

echo "🏷️  Creating and pushing tag v${VERSION}..."
git tag "v${VERSION}" "$RELEASE_COMMIT"
git push -q origin "$RELEASE_BRANCH" "v${VERSION}"
RELEASE_PUSHED=true

echo "📤 Creating GitHub Release..."
# Mark as pre-release only for versions carrying a semver pre-release suffix
# (e.g. 1.0.0-beta4). Stable versions (1.0.0) publish as "Latest release".
# Scalar + ${x:+...} keeps this safe under `set -u` on bash 3.2 (macOS).
PRERELEASE_FLAG=""
if [[ "$VERSION" == *-* ]]; then
    PRERELEASE_FLAG="--prerelease"
    echo "   $VERSION is a pre-release → marking GitHub Release as pre-release"
else
    echo "   $VERSION is stable → publishing as Latest release"
fi
RELEASE_NOTES_FILE=$(mktemp)
awk -v v="$VERSION" '$0 ~ "^## \\[" v "\\]" {f=1; next} /^## \[/ {if (f) exit} f' CHANGELOG.md > "$RELEASE_NOTES_FILE"
if [ ! -s "$RELEASE_NOTES_FILE" ]; then
    echo "   ⚠️  No CHANGELOG.md section for ${VERSION}; write the notes on the release page"
    echo "See CHANGELOG.md for details." > "$RELEASE_NOTES_FILE"
fi
gh release create "v${VERSION}" \
    "$SPARKLE_ZIP" \
    "$SPARKLE_DMG" \
    --title "KeyPath ${VERSION}" \
    ${PRERELEASE_FLAG:+"$PRERELEASE_FLAG"} \
    --verify-tag \
    --notes-file "$RELEASE_NOTES_FILE"
rm -f "$RELEASE_NOTES_FILE"

echo "🔀 Opening the release PR..."
# master accepts changes only through the merge queue. Sparkle users get the
# update once this merges, because SUFeedURL reads appcast.xml from master.
RELEASE_PR_HEAD="$RELEASE_BRANCH"
if [ "$RELEASE_BASE" != master ]; then
    RELEASE_PR_HEAD=$(release_appcast_branch "$VERSION" "$RELEASE_COMMIT")
fi
RELEASE_PR_URL=$(gh pr create --base master --head "$RELEASE_PR_HEAD" \
    --title "chore: release ${VERSION} (version bump and signed appcast)" \
    --body "Signed Sparkle appcast and version bump for [v${VERSION}](https://github.com/malpern-labs/KeyPath/releases/tag/v${VERSION}). Sparkle users get the update when this merges.")
RELEASE_PR_STATUS="queued to merge"
if ! gh pr merge "$RELEASE_PR_URL" --auto --merge; then
    RELEASE_PR_STATUS="NOT queued: merge it by hand"
    echo "   ⚠️  Could not enable auto-merge. Until $RELEASE_PR_URL merges, Sparkle users do not get ${VERSION}." >&2
fi
echo "   Release PR: $RELEASE_PR_URL ($RELEASE_PR_STATUS)"

echo "🌐 Updating gh-pages download link..."
GHPAGES_WORKTREE=$(find_worktree_for_branch gh-pages)
if [ -n "$GHPAGES_WORKTREE" ]; then
    echo "   Using existing gh-pages worktree: $GHPAGES_WORKTREE"
else
    TEMP_GHPAGES_WORKTREE=$(mktemp -d)
    GHPAGES_WORKTREE="$TEMP_GHPAGES_WORKTREE"
    git worktree add "$GHPAGES_WORKTREE" gh-pages
fi

if ! git -C "$GHPAGES_WORKTREE" diff --quiet || ! git -C "$GHPAGES_WORKTREE" diff --cached --quiet; then
    echo "❌ gh-pages worktree has uncommitted tracked changes: $GHPAGES_WORKTREE" >&2
    exit 1
fi

DMG_URL="https://github.com/malpern-labs/KeyPath/releases/download/v${VERSION}/KeyPath-${VERSION}.dmg"
if [ -f "$GHPAGES_WORKTREE/index.md" ]; then
    # Replace any existing DMG download link with the new version
    sed -i '' "s|https://github.com/malpern\(-labs\)\{0,1\}/KeyPath/releases/download/[^\"]*\.dmg|${DMG_URL}|g" "$GHPAGES_WORKTREE/index.md"
    # The download buttons also name the version.
    sed -i '' "s|>Download KeyPath [0-9][0-9A-Za-z.-]* <|>Download KeyPath ${VERSION} <|g" "$GHPAGES_WORKTREE/index.md"
    if ! grep -q ">Download KeyPath ${VERSION} <" "$GHPAGES_WORKTREE/index.md"; then
        echo "   ⚠️  Download button text not found in index.md — update its version by hand"
    fi
    cd "$GHPAGES_WORKTREE"
    git add index.md
    if git diff --cached --quiet; then
        echo "   ℹ️  Download link already current"
    else
        git commit -m "chore: update download link to v${VERSION}"
        git push origin gh-pages
        echo "   ✅ gh-pages download link updated"
        # publish-guides.sh started a rebuild before this link existed.
        kp_rebuild_public_site
    fi
    cd "$REPO_ROOT"
else
    echo "   ⚠️  index.md not found on gh-pages — update manually"
fi

echo "🍺 Updating Homebrew cask..."
HOMEBREW_TAP="/opt/homebrew/Library/Taps/malpern/homebrew-tap"
HOMEBREW_STATUS="not updated"
HOMEBREW_TEMP_CLONE=""
if [ ! -d "$HOMEBREW_TAP" ]; then
    # Not tapped on this Mac: update the tap repository from a temporary clone.
    HOMEBREW_TEMP_CLONE=$(mktemp -d)
    if git clone -q https://github.com/malpern/homebrew-tap "$HOMEBREW_TEMP_CLONE"; then
        HOMEBREW_TAP="$HOMEBREW_TEMP_CLONE"
    else
        HOMEBREW_TAP=""
    fi
fi
if [ -n "$HOMEBREW_TAP" ] && [ -d "$HOMEBREW_TAP" ]; then
    DMG_SHA256=$(shasum -a 256 "$SPARKLE_DMG" | awk '{print $1}')
    CASK_FILE="$HOMEBREW_TAP/Casks/keypath.rb"
    if [ -f "$CASK_FILE" ]; then
        sed -i '' "s|version \".*\"|version \"${VERSION}\"|" "$CASK_FILE"
        sed -i '' "s|sha256 \".*\"|sha256 \"${DMG_SHA256}\"|" "$CASK_FILE"
        cd "$HOMEBREW_TAP"
        git add Casks/keypath.rb
        if git diff --cached --quiet; then
            HOMEBREW_STATUS="already at v${VERSION}"
            echo "   ✅ Homebrew cask already at v${VERSION}"
        elif git commit -q -m "chore: update keypath cask to v${VERSION}" && git push -q; then
            HOMEBREW_STATUS="updated to v${VERSION}"
            echo "   ✅ Homebrew cask updated to v${VERSION}"
        else
            echo "   ⚠️  Could not push the Homebrew cask; update malpern/homebrew-tap by hand" >&2
        fi
        cd "$REPO_ROOT"
    else
        echo "   ⚠️  Cask file not found at $CASK_FILE — update manually"
    fi
else
    echo "   ⚠️  Could not reach the Homebrew tap; update malpern/homebrew-tap by hand"
fi
if [ -n "$HOMEBREW_TEMP_CLONE" ]; then
    rm -rf "$HOMEBREW_TEMP_CLONE"
fi

echo ""
echo "🎉 Release v${VERSION} published!"
echo "   • GitHub Release: https://github.com/malpern-labs/KeyPath/releases/tag/v${VERSION}"
echo "   • Release PR: ${RELEASE_PR_URL} (${RELEASE_PR_STATUS}; Sparkle users get the update once it merges)"
echo "   • Website download link updated"
echo "   • Homebrew cask: ${HOMEBREW_STATUS}"
echo ""
echo "📋 Once the release PR merges, run: git pull --ff-only"
echo ""
"$SCRIPT_DIR/verify-public-release.sh" "$VERSION" --wait
