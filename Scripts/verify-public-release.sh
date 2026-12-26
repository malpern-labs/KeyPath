#!/bin/bash
# Checks what the public gets for a released version: the download, the installer
# window, Homebrew, the website and the update feed. Changes nothing.
#
#   Scripts/verify-public-release.sh 1.6.0          check once
#   Scripts/verify-public-release.sh 1.6.0 --wait   keep trying for up to 40 minutes
#                                                   while the site and feed catch up
set -euo pipefail
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || { echo "Usage: $0 X.Y.Z [--wait]" >&2; exit 2; }
ATTEMPTS=1
[ "${2:-}" = "--wait" ] && ATTEMPTS=${KEYPATH_VERIFY_ATTEMPTS:-60}
DMG_URL="https://github.com/malpern-labs/KeyPath/releases/download/v${VERSION}/KeyPath-${VERSION}.dmg"
CASK_URL=https://raw.githubusercontent.com/malpern/homebrew-tap/HEAD/Casks/keypath.rb
SITE_URL=https://malpern.github.io/KeyPath/
FEED_URL=https://raw.githubusercontent.com/malpern-labs/KeyPath/master/appcast.xml

WORK=$(mktemp -d)
MOUNT="$WORK/mount"
cleanup() {
    if [ -d "$MOUNT/KeyPath.app" ]; then hdiutil detach "$MOUNT" >/dev/null 2>&1 || return 0; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0
# check LABEL COMMAND...: tries until it passes or the attempts run out.
check() {
    local label=$1 attempt; shift
    for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
        if "$@" >/dev/null 2>&1; then echo "✅ $label"; return 0; fi
        [ "$attempt" -lt "$ATTEMPTS" ] && sleep "${KEYPATH_VERIFY_INTERVAL:-40}"
    done
    echo "❌ $label"
    FAILED=1
}

download() { curl -fsSL -o "$WORK/KeyPath.dmg" "$DMG_URL"; }
mounted() { mkdir -p "$MOUNT" && hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$WORK/KeyPath.dmg"; }
# The branded window keeps its artwork and layout in these two hidden files.
branded() { [ -s "$MOUNT/.background.tiff" ] && [ -s "$MOUNT/.DS_Store" ] && [ -L "$MOUNT/Applications" ]; }
version() { [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MOUNT/KeyPath.app/Contents/Info.plist")" = "$VERSION" ]; }
trusted() { codesign --verify --deep --strict "$MOUNT/KeyPath.app" && spctl -a "$MOUNT/KeyPath.app"; }
cask() { curl -fsSL "$CASK_URL" > "$WORK/cask" && grep -q "$(shasum -a 256 "$WORK/KeyPath.dmg" | cut -d' ' -f1)" "$WORK/cask"; }
site() { curl -fsSL "$SITE_URL" > "$WORK/site" && grep -qF "$DMG_URL" "$WORK/site"; }
feed() { curl -fsSL "$FEED_URL" > "$WORK/feed" && grep -qF "<sparkle:shortVersionString>${VERSION}<" "$WORK/feed"; }

echo "🔎 Checking the public KeyPath ${VERSION}..."
check "Download" download
check "Installer opens" mounted
check "Branded installer window" branded
check "App version" version
check "Signed and notarized" trusted
check "Homebrew has the same file" cask
check "Website offers it" site
check "Update feed offers it" feed
[ "$FAILED" -eq 0 ] || { echo "❌ KeyPath ${VERSION} is not fully available yet" >&2; exit 1; }
echo "✅ KeyPath ${VERSION} is available everywhere"
