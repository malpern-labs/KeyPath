# Replace the app as a person would. `sum` is set by the caller.
# shellcheck shell=bash disable=SC2154
set -e
curl -sS --max-time 60 -o /tmp/new.zip http://10.211.55.2:8765/new.zip
[ "$(shasum -a 256 /tmp/new.zip | cut -d' ' -f1)" = "$sum" ]
rm -rf /tmp/new /tmp/KeyPath-old.app; mkdir /tmp/new; ditto -x -k /tmp/new.zip /tmp/new
codesign --verify --deep --strict /tmp/new/KeyPath.app
pkill -x KeyPath || true; sleep 3
mv /Applications/KeyPath.app /tmp/KeyPath-old.app; ditto /tmp/new/KeyPath.app /Applications/KeyPath.app
open -a /Applications/KeyPath.app; sleep 12; echo replaced
