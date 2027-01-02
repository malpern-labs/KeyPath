#!/bin/bash
# Checks what the public gets for a released version: the download, the installer
# window, Homebrew, the website and the update feed. Changes nothing.
#
#   Scripts/verify-public-release.sh 1.6.0          check once
#   Scripts/verify-public-release.sh 1.6.0 --wait   keep trying for up to 80 minutes
#                                                   while the site and feed catch up
set -euo pipefail
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || { echo "Usage: $0 X.Y.Z [--wait]" >&2; exit 2; }
# One retry budget for the whole run: 120 tries, 40 seconds apart. The feed
# changes only once the release PR has passed CI and the merge queue.
RETRIES=0
[ "${2:-}" = "--wait" ] && RETRIES=120
DMG_URL="https://github.com/malpern-labs/KeyPath/releases/download/v${VERSION}/KeyPath-${VERSION}.dmg"
CASK_URL=https://raw.githubusercontent.com/malpern/homebrew-tap/HEAD/Casks/keypath.rb
SITE_URL=https://malpern.github.io/KeyPath/
# The app downloads newer Help for its exact version from here.
HELP_URL=https://malpern.github.io/KeyPath/offline-help/${VERSION}/manifest.json
FEED_URL=https://raw.githubusercontent.com/malpern-labs/KeyPath/master/appcast.xml

WORK=$(mktemp -d)
MOUNT="$WORK/mount"
MOUNTED=0
cleanup() {
    if [ "$MOUNTED" = 1 ]; then hdiutil detach "$MOUNT" >/dev/null 2>&1 || return 0; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0
# check LABEL COMMAND...: one try.
check() {
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "✅ $label"; return 0; fi
    echo "❌ $label"
    FAILED=1
}
# wait_for LABEL COMMAND...: for things that catch up after a release.
wait_for() {
    while ! "${@:2}" >/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
        RETRIES=$((RETRIES - 1))
        sleep 40
    done
    check "$@"
}

download() { curl -fsSL -o "$WORK/KeyPath.dmg" "$DMG_URL"; }
mounted() { mkdir -p "$MOUNT" && hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$WORK/KeyPath.dmg" && MOUNTED=1; }
# The branded window keeps its artwork and layout in these two hidden files.
branded() { [ -s "$MOUNT/.background.tiff" ] && [ -s "$MOUNT/.DS_Store" ] && [ -L "$MOUNT/Applications" ]; }
version() { [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MOUNT/KeyPath.app/Contents/Info.plist")" = "$VERSION" ]; }
trusted() { codesign --verify --deep --strict "$MOUNT/KeyPath.app" && spctl -a "$MOUNT/KeyPath.app"; }
cask() { [ -s "$WORK/KeyPath.dmg" ] && curl -fsSL "$CASK_URL" > "$WORK/cask" && grep -q "$(shasum -a 256 "$WORK/KeyPath.dmg" | cut -d' ' -f1)" "$WORK/cask"; }
site() { curl -fsSL "$SITE_URL" > "$WORK/site" && grep -qF "$DMG_URL" "$WORK/site"; }
help_feed() { curl -fsSL "$HELP_URL" > "$WORK/help" && grep -qF "\"$VERSION\"" "$WORK/help"; }
feed() { curl -fsSL "$FEED_URL" > "$WORK/feed" && grep -qF "<sparkle:shortVersionString>${VERSION}<" "$WORK/feed"; }

echo "🔎 Checking the public KeyPath ${VERSION}..."
check "Download" download
check "Installer opens" mounted
check "Branded installer window" branded
check "App version" version
check "Signed and notarized" trusted
wait_for "Homebrew has the same file" cask
wait_for "Website offers it" site
wait_for "Help for this version" help_feed
wait_for "Update feed offers it" feed
[ "$FAILED" -eq 0 ] || { echo "❌ KeyPath ${VERSION} is not fully available yet" >&2; exit 1; }
echo "✅ KeyPath ${VERSION} is available everywhere"
