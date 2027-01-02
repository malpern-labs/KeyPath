# Update with KeyPath's own updater. Needs a build whose version number is below the public one, and the real feed.
# shellcheck shell=bash
failed=0
version() { defaults read /Applications/KeyPath.app/Contents/Info CFBundleShortVersionString 2>/dev/null; }
before=$(version)
$PB menu click $T --path "KeyPath > Check for Updates…" 2>&1 | grep -iE 'error|fail'
press SPUUserUpdateChoiceInstall 5 || { snap offer; failed=1; }
for _ in $(seq 1 15); do [ -n "$(screen_center 'Install and Relaunch')" ] && break; sleep 1; done
press "Install and Relaunch" 3 || { snap ready; failed=1; }
for _ in $(seq 1 25); do [ "$(version)" != "$before" ] && "$C" service status 2>&1 | grep -q '"state" : "running"' && break; sleep 1; done
[ "$(version)" != "$before" ] || { failed=1; echo "STILL $before"; }
"$C" service status 2>&1 | grep -q '"state" : "running"' || { failed=1; echo "REMAPPING DID NOT START"; }
snap updated
[ "$failed" = 0 ] && echo "updated from $before to $(version); remapping is running"
