#!/usr/bin/env bash
# Render the picture tests and collect every picture that differs from its reference.
#
#   render-pictures.sh <output-folder>
#
# <output>/after   new pictures, laid out like __Snapshots__, ready to copy over it
# <output>/before  the references they differ from; a new picture has none
#
# A changed picture is a result, so it exits 0. It fails when the tests did not
# run to the end, or a test failed without leaving a picture.
set -euo pipefail

OUT="${1:?usage: render-pictures.sh <output-folder>}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$ROOT"
REFS=Tests/KeyPathSnapshotTests/__Snapshots__
LOG="${KEYPATH_TEST_LOG:-$ROOT/test_output.safe.txt}"
mkdir -p "$OUT/after" "$OUT/before"
OUT="$(cd "$OUT" && pwd -P)"
renders="$(mktemp -d)"
trap 'rm -rf "$renders"' EXIT

rc=0
KEYPATH_TEST_LOG="$LOG" SNAPSHOT_ARTIFACTS="$renders" ./Scripts/test-lane.sh snapshot || rc=$?

# A picture that differs lands in SNAPSHOT_ARTIFACTS. One with no reference is
# recorded in place, so git sees it as a new file.
if [ -d "$renders" ]; then
    (cd "$renders" && find . -name '*.png') | while IFS= read -r picture; do
        mkdir -p "$OUT/after/$(dirname "$picture")"
        cp "$renders/$picture" "$OUT/after/$picture"
    done
fi
git ls-files --others --exclude-standard -- "$REFS" | while IFS= read -r picture; do
    name="${picture#"$REFS"/}"
    mkdir -p "$OUT/after/$(dirname "$name")"
    cp "$picture" "$OUT/after/$name"
done
(cd "$OUT/after" && find . -name '*.png') | while IFS= read -r picture; do
    if git cat-file -e "HEAD:$REFS/${picture#./}" 2>/dev/null; then
        mkdir -p "$OUT/before/$(dirname "$picture")"
        cp "$REFS/$picture" "$OUT/before/$picture"
    fi
done

count_results() { grep -acE "Test Case '.*' $1 " "$LOG" 2>/dev/null || true; }
passed=$(count_results passed)
failed=$(count_results failed)
changed=$(find "$OUT/after" -name '*.png' | wc -l | tr -d ' ')

{
    echo "## Pictures"
    echo
    echo "$passed tests matched, $failed did not. $changed pictures are new or different."
    echo
    (cd "$OUT/after" && find . -name '*.png' | sort | sed 's|^\./\(.*\)$|- `\1`|')
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

if [ "$rc" -eq 124 ] || [ "$((passed + failed))" -eq 0 ]; then
    echo "The picture tests did not finish (exit $rc)." >&2
    exit 1
fi
if [ "$rc" -ne 0 ] && [ "$changed" -eq 0 ]; then
    echo "The picture tests failed without leaving a picture (exit $rc)." >&2
    exit 1
fi
