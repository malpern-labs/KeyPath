#!/usr/bin/env bash
set -euo pipefail

# A missing rg exits 127, which would otherwise read as "no hits".
command -v rg >/dev/null || { echo "❌ ripgrep (rg) is required" >&2; exit 1; }

ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
HITS="$(mktemp)"
trap 'rm -f "$HITS"' EXIT

# rg exits 0 on a match, 1 on none, and 2 on an error such as a missing path.
# Only 1 is a pass.
search() {
  local rc=0
  rg "$@" >"$HITS" || rc=$?
  if (( rc > 1 )); then
    echo "❌ rg failed (exit $rc)" >&2
    exit 1
  fi
  return "$rc"
}

# A folder the code has moved out of has nothing to find, which is not a pass.
require_files() {
  local folder="$1" fewest="$2" count
  count="$(rg --files -g '*.swift' "$ROOT/$folder" | wc -l | tr -d ' ')" || count=0
  if (( count < fewest )); then
    echo "❌ $folder has $count Swift files, not at least $fewest. Has the code moved?" >&2
    exit 1
  fi
}
require_files Sources/KeyPathInstallationWizard 35
require_files Sources/KeyPathWizardCore 5
require_files Tests 400

# Disallow Task.sleep in wizard code and Swift tests. A pause that waits for
# nothing may stay, with its reason on the same line: "// sleep-ok: why".
if search "Task\\.sleep" "$ROOT/Sources/KeyPathInstallationWizard" "$ROOT/Sources/KeyPathWizardCore" "$ROOT/Sources/KeyPathAppKit/InstallationWizard" &&
   grep -vE '// sleep-ok: .+' "$HITS"; then
  echo "❌ Task.sleep found in wizard sources, on the lines above."
  echo "Replace with readiness polling / health checks."
  exit 1
fi

if search "Task\\.sleep|Thread\\.sleep|usleep" "$ROOT/Tests" -g '*.swift'; then
  echo "❌ Real sleeps found in Swift tests:"
  cat "$HITS"
  echo "Use injected clocks, expectations, Task.yield(), or DEBUG-only drains instead."
  exit 1
fi

echo "✅ No Task.sleep in wizard sources."
echo "✅ No real sleeps in Swift tests."
