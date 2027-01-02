# Update with KeyPath's own updater. Needs a build whose version number is below the public one, and the real feed.
# shellcheck shell=bash
failed=0
version() { defaults read /Applications/KeyPath.app/Contents/Info CFBundleShortVersionString 2>/dev/null; }
before=$(version)
$PB menu click $T --path "KeyPath > Check for Updates…" 2>&1 | grep -iE 'error|fail'
# Sparkle's windows are asked for by title: a look at the whole screen describes KeyPath's main window instead. The
# offer needs the feed and the notes, and the next window the whole download, so give both time.
press_in() { # press_in SECONDS WINDOW IDENTIFIER
    local until=$((SECONDS + $1)); W=$2
    while [ "$SECONDS" -lt "$until" ]; do
        # When the update was already downloaded in the background, the first button installs it without a second window.
        [ "$(version)" = "$before" ] || return 0
        # Pressing the second button closes the app, so the click itself can't be confirmed. The version is, below.
        [ -z "$(eid "$3")" ] || { clickid "$3"; return 0; }
        sleep 1
    done
    echo "NOT IN \"$2\" after waiting: $3. Windows: $(wins)"; return 1
}
press_in 30 "Software Update" SPUUserUpdateChoiceInstall || { snap offer; failed=1; }
press_in 60 "Updating KeyPath" SUStatusInstallAndRelaunch || { snap ready; failed=1; }
for _ in $(seq 1 25); do [ "$(version)" != "$before" ] && "$C" service status 2>&1 | grep -q '"state" : "running"' && break; sleep 1; done
[ "$(version)" != "$before" ] || { failed=1; echo "STILL $before"; }
"$C" service status 2>&1 | grep -q '"state" : "running"' || { failed=1; echo "REMAPPING DID NOT START"; }
snap updated
[ "$failed" = 0 ] && echo "updated from $before to $(version); remapping is running"
