#!/usr/bin/env bash
# Try the build being released as the installed app, with real key presses, and
# fail unless that really happened.
#
# Tests and pictures do not type. On 2026-12-26 a real keyboard found lost
# letters that every test had passed, and 1.6.1 went public without anyone
# having typed on it. release.sh calls this once the build is installed and
# before anything is published.
#
# Usage: release-installed-checks.sh <built KeyPath.app> [installed KeyPath.app]
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
PROJECT_DIR=$(cd "$SCRIPT_DIR/.." >/dev/null && pwd)
BUILT=${1:?usage: release-installed-checks.sh <built KeyPath.app> [installed KeyPath.app]}
INSTALLED=${2:-/Applications/KeyPath.app}
LOG="${KEYPATH_RELEASE_INSTALLED_LOG:-$PROJECT_DIR/test_output.release-installed.txt}"

# Trying some other build proves nothing about this one.
for part in Contents/MacOS/KeyPath Contents/MacOS/keypath-cli; do
    if ! cmp -s "$BUILT/$part" "$INSTALLED/$part"; then
        echo "❌ $INSTALLED is not the build being released ($part differs), so it was not tried." >&2
        exit 1
    fi
done

# One exception, for 1.7.0 only: on December 31, 2026 Micah chose to release it without
# the typing test, because the test keyboard could not be reached. Everything else still runs.
UNTYPED_VERSION=1.7.0
if [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT/Contents/Info.plist" 2>/dev/null)" = "$UNTYPED_VERSION" ]; then
    echo "⚠️  $UNTYPED_VERSION is released WITHOUT the typing test, as Micah decided. Running the other checks..."
    if ! "$SCRIPT_DIR/qa-installed-app.py" --app "$INSTALLED" --now; then
        echo "❌ The installed build failed its check." >&2
        exit 1
    fi
    echo "✅ The installed build passed its other checks. Nobody typed on it."
    exit 0
fi

echo "⌨️  Trying the installed build with the test keyboard..."
rm -f "$LOG"
"$SCRIPT_DIR/qa-installed-app.py" --app "$INSTALLED" --typing --now 2>&1 | tee "$LOG"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ]; then
    echo "❌ The installed build failed its check (exit $status). Log: $LOG" >&2
    exit 1
fi
# The check passes without the keyboard when it is not asked to type.
if ! grep -aq 'Checked with real key presses' "$LOG"; then
    echo "❌ No key was pressed, so this release is not checked. Log: $LOG" >&2
    exit 1
fi
echo "✅ The installed build passed, typing included"
