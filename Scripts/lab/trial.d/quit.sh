# Quit stops remapping and gives Caps Lock back. Opening KeyPath again starts it, with nothing else changed.
# shellcheck shell=bash
left() { pgrep -fl 'KeyPath.app/Contents' | grep -v Autoupdate; }
failed=0
$PB menu click $T --path "KeyPath > Quit KeyPath" 2>&1 | grep -iE 'error|fail'
for _ in $(seq 1 20); do [ -z "$(left)" ] && break; sleep 1; done
[ -z "$(left)" ] && echo "quit; nothing of KeyPath is running" || { failed=1; echo "STILL RUNNING:"; left; snap quit; }
/usr/bin/hidutil property --get UserKeyMapping | grep -q Src && { failed=1; echo "CAPS LOCK IS STILL CHANGED"; }
open -a /Applications/KeyPath.app
for _ in $(seq 1 12); do "$C" service status 2>&1 | grep -q '"state" : "running"' && break; sleep 2; done
"$C" service status 2>&1 | grep -q '"state" : "running"' && echo "opened again; remapping is running" || { failed=1; echo "REMAPPING DID NOT START"; snap reopened; }
