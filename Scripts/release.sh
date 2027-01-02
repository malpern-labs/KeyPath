#!/bin/bash
set -euo pipefail

# KeyPath Release Script
# A release is built once, tried, and then published as it is. Three commands:
#
#   ./Scripts/release.sh --prepare 1.2.0    # Build, sign and notarize the final files. Publishes and installs nothing.
#   ./Scripts/lab/trial all ...             # Try that very file; --prepare prints the whole command.
#   ./Scripts/release.sh --publish 1.2.0    # Install it here, type on it, and publish those same files.
#
# Also:
#   ./Scripts/release.sh --dry-run 1.2.0    # Show what would happen without doing it
#   ./Scripts/release.sh --refresh-keyboard-data
#   ./Scripts/release.sh --no-doctor        # Skip release-doctor preflight

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
REPO_ROOT="${SCRIPT_DIR%/Scripts}"
source "$SCRIPT_DIR/lib/xcode.sh"
source "$SCRIPT_DIR/lib/public-site.sh"
source "$SCRIPT_DIR/lib/worktree.sh"
# shellcheck source=Scripts/lib/release-prepared.sh
source "$SCRIPT_DIR/lib/release-prepared.sh"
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
MODE=""
SKIP_NOTARIZE=false
REFRESH_KEYBOARD_DATA=false
RUN_DOCTOR=true
NEW_VERSION=""
TEMP_GHPAGES_WORKTREE=""
PRIVATE_DIR=""
BUMPED=false
RELEASE_WORKTREE=""
RELEASE_PUSHED=false
RELEASE_CREATED=false
RESUMING=false
FINISHED=false

cleanup() {
    # The version number belongs to the release commit, never to this checkout.
    if [ "$BUMPED" = true ]; then
        git -C "$REPO_ROOT" checkout -q -- "$INFO_PLIST" || true
    fi
    if [ -n "$PRIVATE_DIR" ]; then
        # Only publishing takes the lock, and gives it back by itself unless it stopped.
        if type keypath_release_deploy_lock >/dev/null 2>&1; then keypath_release_deploy_lock; fi
        rm -rf "$PRIVATE_DIR"
    fi
    if [ -n "$TEMP_GHPAGES_WORKTREE" ]; then
        git worktree remove "$TEMP_GHPAGES_WORKTREE" 2>/dev/null || true
    fi
    if [ -n "$RELEASE_WORKTREE" ] && [ -d "$RELEASE_WORKTREE" ]; then
        git worktree remove --force "$RELEASE_WORKTREE" 2>/dev/null || true
    fi
    if [ "$RELEASE_CREATED" = true ] && [ "$RELEASE_PUSHED" = false ]; then
        # Drop the local branch and tag so a rerun starts clean. If GitHub did get them, the rerun fetches them.
        git branch -D "$RELEASE_BRANCH" >/dev/null 2>&1 || true
        git tag -d "v${VERSION}" >/dev/null 2>&1 || true
    fi
    if [ "$RELEASE_CREATED" = true ] && [ "$FINISHED" = false ]; then
        echo "" >&2
        echo "❌ KeyPath ${VERSION} is not completely published. Run the same command again: it finds out" >&2
        echo "   what is already public, and does the rest." >&2
    fi
}
trap cleanup EXIT

usage() {
    echo "Usage: $0 --prepare|--publish|--dry-run [--no-doctor] [--refresh-keyboard-data] [--skip-notarize dry-run only] [X.Y.Z[-prerelease]]"
}

# Parse arguments
for arg in "$@"; do
    case $arg in
        --dry-run)
            DRY_RUN=true
            ;;
        --prepare|--publish)
            if [ -n "$MODE" ]; then usage; exit 1; fi
            MODE="${arg#--}"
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

if [ "$DRY_RUN" = false ] && { [ -z "$MODE" ] || [ -z "$NEW_VERSION" ]; }; then
    echo "❌ Say which step, and the version: --prepare X.Y.Z builds it, --publish X.Y.Z sends out the build that was tried." >&2
    usage
    exit 1
fi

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

# Before anything changes the tree (the version bump below). The doctor can be
# skipped for script debugging; these checks cannot. Nothing is published unless
# a person confirmed the Xcode that built it. Preparing publishes nothing, so
# the app records which Xcode built it, and publishing asks about that one.
if [ "$MODE" = prepare ] && [ "$DRY_RUN" = false ]; then
    keypath_use_selected_xcode
    release_xcode_version="$(keypath_xcode_version "$DEVELOPER_DIR" || true)"
    if keypath_xcode_looks_beta "$DEVELOPER_DIR" "$release_xcode_version"; then
        echo "❌ Selected Xcode looks like a beta; select a released Xcode before shipping" >&2
        exit 1
    fi
    RELEASE_SOURCE=$(git rev-parse HEAD)
    release_prepared_source_is "$RELEASE_SOURCE" || exit 1
    if [ -n "$NEW_VERSION" ] && [ -n "$(git ls-remote origin "refs/tags/v$NEW_VERSION")" ]; then
        # These files may be the only copy of what a stopped publish still has to send out.
        echo "❌ v$NEW_VERSION is already on GitHub. Finish it with --publish, or choose the next version." >&2
        exit 1
    fi
elif [ "$DRY_RUN" = false ]; then
    keypath_use_selected_xcode
    # Everything below uses this private copy, so what is checked is what goes out.
    PREPARED_AT=$(release_prepared_dir "$NEW_VERSION")
    PRIVATE_DIR=$(mktemp -d)
    release_prepared_take "$NEW_VERSION" "$PRIVATE_DIR" || exit 1
    export KEYPATH_PREPARED_RELEASES="$PRIVATE_DIR"
    RELEASE_BASE=$(release_prepared_field "$NEW_VERSION" base)
    PUBLIC_ZIP_SHA=""
    # The tag goes out first, with its branch. Once it is there, this run finishes an earlier one.
    PUBLIC_TAG=$(git ls-remote origin "refs/tags/v$NEW_VERSION")
    if [ -n "$PUBLIC_TAG" ]; then
        RESUMING=true
        git fetch -q origin "+refs/tags/v$NEW_VERSION:refs/tags/v$NEW_VERSION"
        if ! git log -1 --format=%B "v$NEW_VERSION" | grep -qx "zip sha256: $(release_prepared_field "$NEW_VERSION" "sha256 KeyPath-$NEW_VERSION.zip")"; then
            echo "❌ v$NEW_VERSION is already on GitHub, for other files than the prepared ones. Choose the next version." >&2
            exit 1
        fi
        echo "↩️  v$NEW_VERSION is already on GitHub, for these files. Finishing that release."
    elif [ "$RELEASE_BASE" = master ]; then
        # People update from the public version, so the trial must have started there.
        PUBLIC_ZIP_SHA=$(gh release view --json assets -q '.assets[] | select(.name | endswith(".zip")) | .digest' | sed 's/^sha256://')
        if [[ ! "$PUBLIC_ZIP_SHA" =~ ^[0-9a-f]{64}$ ]]; then
            echo "❌ Could not read the public version's checksum from GitHub." >&2
            exit 1
        fi
    fi
    # Says first if the files changed, were never tried, or come from other source.
    release_prepared_check "$NEW_VERSION" "$PREPARED_AT" "$PUBLIC_ZIP_SHA" "$RESUMING" || exit 1
    release_xcode_build="$(release_prepared_field "$NEW_VERSION" xcode)"
    if ! keypath_xcode_confirmed "$release_xcode_build"; then
        echo "❌ Confirm Xcode build ${release_xcode_build:-unknown}, which built $NEW_VERSION, is a released Xcode: rerun with KEYPATH_CONFIRM_XCODE=${release_xcode_build:-<build>}" >&2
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
if [ "$MODE" = publish ] && [ "$DRY_RUN" = false ]; then
    VERSION="$NEW_VERSION"
    RELEASE_BUILD_NUMBER="$(release_prepared_field "$VERSION" build)"
elif [ -n "$NEW_VERSION" ]; then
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
        BUMPED=true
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
    echo "   ${STEP}. Keep those files in $(release_prepared_dir "$VERSION")"
    STEP=$((STEP + 1))
    echo ""
    echo "   Then Scripts/lab/trial all tries that zip, and --publish would:"
    echo "   ${STEP}. Check the files are the ones that passed, install them here and type on them"
    STEP=$((STEP + 1))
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
    # This script insists on a confirmed Xcode itself, for the one that built the files.
    KEYPATH_XCODE_CONFIRMED_LATER=1 ./Scripts/release-doctor.sh --ship
fi

if [ "$MODE" = prepare ]; then

if [ "$REFRESH_KEYBOARD_DATA" = true ]; then
    echo "🗂️ Refreshing keyboard detection data..."
    chmod +x ./Scripts/refresh-keyboard-detection-data.sh
    ./Scripts/refresh-keyboard-detection-data.sh
    # The tag must hold what the app holds.
    release_prepared_source_is "$RELEASE_SOURCE" || exit 1
fi

# The release commit and its tag are built on HEAD, so HEAD must be exactly
# the pushed base: no other branch, no unpushed commits. See lib/release-base.sh.
RELEASE_BASE="${KEYPATH_RELEASE_BASE:-master}"
# shellcheck source=Scripts/lib/release-base.sh
source "$SCRIPT_DIR/lib/release-base.sh"
if ! release_base_guard "$RELEASE_BASE"; then
    exit 1
fi
# Also run with --no-doctor: nothing else checks the pictures before a release.
if ! ./Scripts/release-picture-tests.sh; then
    exit 1
fi

# Build the release. It is not installed here and no website changes: that is for
# --publish, once somebody has tried it.
echo "🔨 Building release..."
export SKIP_DEPLOY=1 SKIP_WEBSITE=1
if ! ./build.sh; then
    exit 1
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

source "$SCRIPT_DIR/lib/signing.sh"
if ! kp_staple_validate dist/KeyPath.app; then
    echo "❌ The app has no valid notarization ticket, so it could never be published." >&2
    exit 1
fi
if ! release_prepared_save "$VERSION" "$RELEASE_SOURCE" "$RELEASE_BASE" dist/sparkle dist/KeyPath.app "$INFO_PLIST"; then
    echo "❌ Could not keep the finished files." >&2
    exit 1
fi
echo "📦 KeyPath $VERSION is ready to try. Nothing was published or installed."
echo "   Next, try this exact file, upgrading from the public version:"
echo "   ./Scripts/lab/trial all --zip $(release_prepared_dir "$VERSION")/KeyPath-${VERSION}.zip --commit $RELEASE_SOURCE --from <the public version's zip>"
echo "   Then publish it: KEYPATH_CONFIRM_XCODE=$(release_prepared_field "$VERSION" xcode) ./Scripts/release.sh --publish $VERSION"
exit 0

fi # --prepare

# --- Publishing what was prepared and tried ---

PREPARED=$(release_prepared_dir "$VERSION")
SPARKLE_ZIP="$PREPARED/KeyPath-${VERSION}.zip"
SPARKLE_DMG="$PREPARED/KeyPath-${VERSION}.dmg"
# shellcheck source=Scripts/lib/release-base.sh
source "$SCRIPT_DIR/lib/release-base.sh"
RELEASE_BRANCH="release/v${VERSION}"
for existing in "refs/tags/v${VERSION}" "refs/heads/${RELEASE_BRANCH}"; do
    if [ "$RESUMING" = false ] && git rev-parse -q --verify "$existing" >/dev/null; then
        echo "❌ ${existing#refs/*/} already exists. Delete it or bump the version." >&2
        exit 1
    fi
done

if [ "$RELEASE_BASE" != master ] && [ -z "${KEYPATH_RELEASE_TRIED_ON:-}" ]; then
    # An older line must not replace the newer build installed on this Mac, so
    # this command cannot count letters on it, and somebody has to say who did.
    echo "❌ A release from $RELEASE_BASE is not installed on this Mac, so this command cannot type on it." >&2
    echo "   Type on the prepared build in a lab VM (Scripts/lab/virtual-typing-check.py), then run" >&2
    echo "   this again with KEYPATH_RELEASE_TRIED_ON=\"where, and what you tried\"." >&2
    exit 1
fi

source "$SCRIPT_DIR/lib/signing.sh"
TRIED_APP="$PRIVATE_DIR/app/KeyPath.app"
ditto -x -k "$SPARKLE_ZIP" "$PRIVATE_DIR/app"
if ! kp_staple_validate "$TRIED_APP"; then
    echo "❌ The prepared app has no valid notarization ticket." >&2
    exit 1
fi
if ! release_prepared_same_app "$TRIED_APP" "$SPARKLE_DMG" "$PRIVATE_DIR/dmg"; then
    echo "❌ The DMG could not be shown to hold the app that was tried." >&2
    exit 1
fi

# The website's branch, wherever it is checked out. Needed below, so it is found before anything goes out.
GHPAGES_WORKTREE=$(kp_worktree_for_branch gh-pages)
if [ -n "$GHPAGES_WORKTREE" ]; then
    echo "🌐 Using the gh-pages worktree: $GHPAGES_WORKTREE"
else
    TEMP_GHPAGES_WORKTREE=$(mktemp -d)
    GHPAGES_WORKTREE="$TEMP_GHPAGES_WORKTREE"
    git worktree add -q "$GHPAGES_WORKTREE" gh-pages
fi
if ! git -C "$GHPAGES_WORKTREE" diff --quiet || ! git -C "$GHPAGES_WORKTREE" diff --cached --quiet; then
    echo "❌ gh-pages worktree has uncommitted tracked changes: $GHPAGES_WORKTREE" >&2
    exit 1
fi
# Also takes along a commit that an earlier run could not push.
git -C "$GHPAGES_WORKTREE" pull -q --rebase origin gh-pages

if [ "$RESUMING" = true ]; then
    # Everything up to the tag was done before the tag went out.
    RELEASE_CREATED=true
    RELEASE_PUSHED=true
    RELEASE_COMMIT=$(git rev-parse "v${VERSION}^{commit}")
else

source "$SCRIPT_DIR/lib/deploy-lock.sh"
source "$SCRIPT_DIR/lib/deploy-app.sh"
keypath_acquire_deploy_lock "release.sh --publish ($REPO_ROOT)" "${KEYPATH_RELEASE_DEPLOY_LOCK_TIMEOUT_SECONDS:-600}"

# The gradual rollout counts from the feed's date, so the feed is made now, not
# when the files were. Before anything is installed: signing it can fail.
source "$SCRIPT_DIR/lib/sparkle.sh"
keypath_load_sparkle_private_key || true
keypath_verify_sparkle_signing_identity "$PREPARED/Info.plist"
SPARKLE_APPCAST="$PRIVATE_DIR/feed/appcast.xml"
keypath_generate_release_appcast "$SPARKLE_ZIP" "$VERSION" "$RELEASE_BUILD_NUMBER" "$REPO_ROOT" "$PRIVATE_DIR/feed"

if [ "$RELEASE_BASE" = master ]; then
    kp_deploy_bundle_to_applications "$TRIED_APP" KeyPath
    # Nothing below may publish a build that nobody has typed on. Also run with --no-doctor.
    if ! ./Scripts/release-installed-checks.sh "$TRIED_APP"; then
        echo "   Nothing was published. This Mac now runs the build that failed." >&2
        exit 1
    fi
else
    echo "⚠️  This command does not type on the build. Tried elsewhere: $KEYPATH_RELEASE_TRIED_ON"
fi
# The rest can wait an hour for the public copy; other work here should not.
keypath_release_deploy_lock

# --- Automated release steps ---

# An older line's guides must not replace the current ones. Nor must this build's,
# if master has newer ones: then only the Help that this version downloads goes out.
# That Help is filed by version, and this checkout still has the previous number.
export KEYPATH_GHPAGES_WORKTREE="$GHPAGES_WORKTREE" KEYPATH_HELP_VERSION="$VERSION"
if [ "$RELEASE_BASE" = master ] && git diff --quiet HEAD origin/master -- guides getting-started migration docs.md images/help; then
    ./Scripts/publish-website-help.sh
else
    echo "ℹ️  The website keeps its guides; publishing only this version's downloadable Help"
    ./Scripts/publish-website-help.sh --only-offline-feed
fi

echo "📝 Committing the version bump and signed appcast on ${RELEASE_BRANCH}..."
# The tag points at this commit, so the published source carries its own version.
RELEASE_WORKTREE=$(mktemp -d)
RELEASE_CREATED=true
git worktree add -q -b "$RELEASE_BRANCH" "$RELEASE_WORKTREE" HEAD
ditto "$SPARKLE_APPCAST" "$RELEASE_WORKTREE/appcast.xml"
ditto "$PREPARED/Info.plist" "$RELEASE_WORKTREE/Sources/KeyPathApp/Info.plist"
git -C "$RELEASE_WORKTREE" add appcast.xml Sources/KeyPathApp/Info.plist
git -C "$RELEASE_WORKTREE" commit -q -m "chore: release ${VERSION} (version bump and signed appcast)" \
    -m "zip sha256: $(release_prepared_field "$VERSION" "sha256 KeyPath-${VERSION}.zip")"
RELEASE_COMMIT=$(git -C "$RELEASE_WORKTREE" rev-parse HEAD)
git worktree remove --force "$RELEASE_WORKTREE"
RELEASE_WORKTREE=""

echo "🏷️  Creating and pushing tag v${VERSION}..."
git tag "v${VERSION}" "$RELEASE_COMMIT"
# Both or neither: a rerun goes by the tag.
git push -q --atomic origin "$RELEASE_BRANCH" "v${VERSION}"
RELEASE_PUSHED=true

fi # not resuming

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
# What is there already, if this finishes an earlier run. GitHub keeps a draft while files upload.
GITHUB_ERROR="$PRIVATE_DIR/github-error"
if GITHUB_HAS=$(gh release view "v${VERSION}" --json isDraft,assets -q '"draft \(.isDraft)", (.assets[] | "\(.name) \(.digest)")' 2>"$GITHUB_ERROR"); then
    for file in "$SPARKLE_ZIP" "$SPARKLE_DMG"; do
        if ! grep -qxF "${file##*/} sha256:$(release_prepared_sha "$file")" <<<"$GITHUB_HAS"; then
            gh release upload "v${VERSION}" "$file" --clobber
        fi
    done
    if grep -qx "draft true" <<<"$GITHUB_HAS"; then
        gh release edit "v${VERSION}" --draft=false
    fi
    echo "   The release page already existed; it has both files"
elif ! grep -q "release not found" "$GITHUB_ERROR"; then
    cat "$GITHUB_ERROR" >&2
    exit 1
else
gh release create "v${VERSION}" \
    "$SPARKLE_ZIP" \
    "$SPARKLE_DMG" \
    --title "KeyPath ${VERSION}" \
    ${PRERELEASE_FLAG:+"$PRERELEASE_FLAG"} \
    --verify-tag \
    --notes-file "$RELEASE_NOTES_FILE"
fi
rm -f "$RELEASE_NOTES_FILE"

echo "🔀 Opening the release PR..."
# master accepts changes only through the merge queue. Sparkle users get the
# update once this merges, because SUFeedURL reads appcast.xml from master.
RELEASE_PR_HEAD="$RELEASE_BRANCH"
if [ "$RELEASE_BASE" != master ]; then
    RELEASE_PR_HEAD=$(release_appcast_branch "$VERSION" "$RELEASE_COMMIT")
fi
# "STATE URL" of the one from an earlier run, if any.
RELEASE_PR=$(gh pr list --head "$RELEASE_PR_HEAD" --state all --json state,url -q '.[0] // empty | "\(.state) \(.url)"')
RELEASE_PR_URL="${RELEASE_PR#* }"
[ -n "$RELEASE_PR" ] || RELEASE_PR_URL=$(gh pr create --base master --head "$RELEASE_PR_HEAD" \
    --title "chore: release ${VERSION} (version bump and signed appcast)" \
    --body "Signed Sparkle appcast and version bump for [v${VERSION}](https://github.com/malpern-labs/KeyPath/releases/tag/v${VERSION}). Sparkle users get the update when this merges.")
RELEASE_PR_STATUS="queued to merge"
if [ "${RELEASE_PR%% *}" = MERGED ]; then
    RELEASE_PR_STATUS="merged"
elif ! gh pr merge "$RELEASE_PR_URL" --auto --merge; then
    RELEASE_PR_STATUS="NOT queued: merge it by hand"
    echo "   ⚠️  Could not enable auto-merge. Until $RELEASE_PR_URL merges, Sparkle users do not get ${VERSION}." >&2
fi
echo "   Release PR: $RELEASE_PR_URL ($RELEASE_PR_STATUS)"

echo "🌐 Updating gh-pages download link..."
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
        git commit -q -m "chore: update download link to v${VERSION}"
        echo "   ✅ gh-pages download link updated"
    fi
    # Always: an earlier run may have committed and not pushed. publish-guides.sh
    # started a rebuild before this link existed.
    git push -q origin gh-pages
    kp_rebuild_public_site
    cd "$REPO_ROOT"
else
    echo "   ⚠️  index.md not found on gh-pages — update manually"
fi

echo "🍺 Updating Homebrew cask..."
HOMEBREW_TAP="${KEYPATH_HOMEBREW_TAP:-/opt/homebrew/Library/Taps/malpern/homebrew-tap}"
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
        # Also takes along a commit that an earlier run could not push.
        git -C "$HOMEBREW_TAP" pull -q --rebase || true
        sed -i '' "s|version \".*\"|version \"${VERSION}\"|" "$CASK_FILE"
        sed -i '' "s|sha256 \".*\"|sha256 \"${DMG_SHA256}\"|" "$CASK_FILE"
        cd "$HOMEBREW_TAP"
        git add Casks/keypath.rb
        if { git diff --cached --quiet || git commit -q -m "chore: update keypath cask to v${VERSION}"; } && git push -q; then
            HOMEBREW_STATUS="at v${VERSION}"
            echo "   ✅ Homebrew cask is at v${VERSION}"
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
FINISHED=true
