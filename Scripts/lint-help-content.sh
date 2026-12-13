#!/bin/bash
# Validate that every offline guide, local cross-link and image can be generated.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUTPUT=$(mktemp -d)
trap 'rm -rf "$OUTPUT"' EXIT
python3 "$ROOT/Scripts/build-offline-help.py" --output "$OUTPUT/bundle" --publish-root "$OUTPUT/feed"
python3 - "$ROOT/Sources/KeyPathApp/Info.plist" "$OUTPUT" <<'PY'
import hashlib
import json
from pathlib import Path
import plistlib
import sys

version = plistlib.loads(Path(sys.argv[1]).read_bytes())['CFBundleShortVersionString']
output = Path(sys.argv[2])
manifest = (output / 'bundle/manifest.json').read_bytes()
package = json.loads(manifest)
feed = output / 'feed' / version
revision = feed / package['revision']
if package['appVersion'] != version or (feed / 'manifest.json').read_bytes() != manifest:
    raise SystemExit('Help feed must match the exact app version and bundled manifest')
if (revision / 'manifest.json').read_bytes() != manifest:
    raise SystemExit('Staged Help revision differs from feed')
for name, digest in package['files'].items():
    if hashlib.sha256((revision / name).read_bytes()).hexdigest() != digest:
        raise SystemExit('Staged Help file differs from manifest: ' + name)
PY
