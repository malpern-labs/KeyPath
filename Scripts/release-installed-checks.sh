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

# When the test keyboard is out of reach, type on this same build in a virtual Mac
# instead. Every letter is counted, but no physical
# keyboard, unplugging or sleep is covered. Only Micah decides to release that way.
if [ -n "${KEYPATH_TYPING_LEASE:-}" ]; then
    echo "⚠️  The test keyboard is NOT used. Typing in the virtual Mac $KEYPATH_TYPING_LEASE instead..."
    if ! "$SCRIPT_DIR/qa-installed-app.py" --app "$INSTALLED" --now; then
        echo "❌ The installed build failed its check." >&2
        exit 1
    fi
    rm -f "$LOG"
    "$SCRIPT_DIR/lab/virtual-typing-check.py" --app "$BUILT" --lease "$KEYPATH_TYPING_LEASE" 2>&1 | tee "$LOG"
    status=${PIPESTATUS[0]}
    if [ "$status" -ne 0 ] || ! grep -aq 'Checked with virtual key presses' "$LOG"; then
        echo "❌ The build failed its typing check in the virtual Mac (exit $status). Log: $LOG" >&2
        exit 1
    fi
    echo "✅ The build passed, typing in a virtual Mac included. No physical keyboard was used."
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
