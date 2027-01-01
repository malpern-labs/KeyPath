# A setup with layers, packs, custom rules and rules for one app.
# shellcheck shell=bash
C=/Applications/KeyPath.app/Contents/MacOS/keypath-cli
failed=0
r() { perl -e "alarm 20; exec @ARGV" "$C" "$@" >/tmp/o 2>&1 || { failed=1; echo "FAILED: $* $(grep -iE "\"(error|message)\"" /tmp/o | head -2 | cut -c1-200)"; }; }
echo eyJwcm9maWxlcyI6W3sibmFtZSI6IkRlZmF1bHQiLCJzZWxlY3RlZCI6dHJ1ZSwiY29tcGxleF9tb2RpZmljYXRpb25zIjp7InJ1bGVzIjpbeyJkZXNjcmlwdGlvbiI6IlRleHRFZGl0IGtleXMiLCJtYW5pcHVsYXRvcnMiOlsKeyJ0eXBlIjoiYmFzaWMiLCJmcm9tIjp7ImtleV9jb2RlIjoicmV0dXJuX29yX2VudGVyIn0sInRvIjpbeyJrZXlfY29kZSI6InRhYiJ9XSwiY29uZGl0aW9ucyI6W3sidHlwZSI6ImZyb250bW9zdF9hcHBsaWNhdGlvbl9pZiIsImJ1bmRsZV9pZGVudGlmaWVycyI6WyJeY29tXFwuYXBwbGVcXC5UZXh0RWRpdCQiXX1dfSwKeyJ0eXBlIjoiYmFzaWMiLCJmcm9tIjp7ImtleV9jb2RlIjoiaiJ9LCJ0byI6W3sia2V5X2NvZGUiOiJ4In1dLCJjb25kaXRpb25zIjpbeyJ0eXBlIjoiZnJvbnRtb3N0X2FwcGxpY2F0aW9uX2lmIiwiYnVuZGxlX2lkZW50aWZpZXJzIjpbIl5jb21cXC5hcHBsZVxcLlRleHRFZGl0JCJdfV19Cl19XX19XX0K | base64 -d > /tmp/karabiner.json
r layer create Work; r rule add h left --layer work; r rule add l right --layer work
r rule add q a; r rule add g --action '{"activateLayer":{"name":"work"}}'
r pack install caps-lock-remap; r pack install home-row-mods
r import karabiner /tmp/karabiner.json --apply
r config apply; r config check
[ "$failed" = 0 ] && echo "setup added"; exit "$failed"
