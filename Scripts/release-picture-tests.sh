#!/usr/bin/env bash
# Run the picture tests for a release and fail unless they really ran.
#
# A plain test run skips these tests and still passes, and no GitHub check runs
# them, so an outdated screen could ship unnoticed. release.sh calls this on the
# commit it is about to build.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
PROJECT_DIR=$(cd "$SCRIPT_DIR/.." >/dev/null && pwd)
LOG="${KEYPATH_RELEASE_PICTURE_LOG:-$PROJECT_DIR/test_output.release-pictures.txt}"

# These render extra previews only when a folder is given for them.
OPTIONAL='(HomeRowTuningPreviewTests|KeyboardStageTuningPreviewTests) '
# Checks the test data, not a screen.
NOT_PICTURES='MockFactoriesTests '

# Nothing inherited may narrow the run, record new pictures or excuse a failure.
unset KEYPATH_TEST_FILTER TEST_FILTER KEYPATH_TEST_SKIP TEST_SKIP SWIFT_TEST_ARGS \
    SNAPSHOT_RECORD KEYPATH_ALLOW_NONZERO_TEST_SUCCESS KEYPATH_TEST_DISABLE_XCTEST

# Wait for a turn where heavy builds take turns.
SLOT=()
if command -v build-slot >/dev/null 2>&1; then SLOT=(build-slot); fi

echo "🖼️  Running the picture tests..."
rm -f "$LOG"
if ! KEYPATH_TEST_LOG="$LOG" TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-600}" \
    ${SLOT[@]+"${SLOT[@]}"} "$SCRIPT_DIR/test-lane.sh" snapshot; then
    echo "❌ The picture tests failed. Log: $LOG" >&2
    exit 1
fi

results() {
    grep -aE "Test Case '-\[KeyPathSnapshotTests\..*\]' $1 " "$LOG" 2>/dev/null || true
}
skipped=$(results skipped | grep -vE "$OPTIONAL" || true)
if [ -n "$skipped" ]; then
    echo "❌ Some picture tests were skipped, so this release is not checked:" >&2
    echo "$skipped" >&2
    exit 1
fi
passed=$(results passed | grep -vcE "$NOT_PICTURES" || true)
if [ "$passed" -eq 0 ]; then
    echo "❌ No picture test ran. Log: $LOG" >&2
    exit 1
fi
echo "✅ $passed picture tests passed"
