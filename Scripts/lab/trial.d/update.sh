# Update with KeyPath's own updater. Needs a build whose version number is below the public one, and the real feed.
# shellcheck shell=bash
failed=0
version() { defaults read /Applications/KeyPath.app/Contents/Info CFBundleShortVersionString 2>/dev/null; }
before=$(version)
$PB menu click $T --path "KeyPath > Check for Updates…" 2>&1 | grep -iE 'error|fail'
# The offer needs the feed and the notes, and the next window the whole download, so give both time.
wait_for() { # wait_for SECONDS NAME...: press the first of these names that appears
    local until=$((SECONDS + $1)) name; shift
    while [ "$SECONDS" -lt "$until" ]; do
        for name in "$@"; do [ -z "$(screen_center "$name")" ] || { press "$name" 2; return; }; done
        sleep 1
    done
    echo "NOT ON SCREEN after waiting: $*. There is:"; on_screen 'install|update|later|skip'; return 1
}
wait_for 30 "Install Update" SPUUserUpdateChoiceInstall || { snap offer; failed=1; }
wait_for 60 "Install and Relaunch" || { snap ready; failed=1; }
for _ in $(seq 1 25); do [ "$(version)" != "$before" ] && "$C" service status 2>&1 | grep -q '"state" : "running"' && break; sleep 1; done
[ "$(version)" != "$before" ] || { failed=1; echo "STILL $before"; }
"$C" service status 2>&1 | grep -q '"state" : "running"' || { failed=1; echo "REMAPPING DID NOT START"; }
snap updated
[ "$failed" = 0 ] && echo "updated from $before to $(version); remapping is running"
