# Settings > Advanced > Uninstall. The app goes to the Trash, a backup to Downloads, and nothing keeps running.
# shellcheck shell=bash
failed=0
bad() { failed=1; echo "FAILED: $*"; }
left() { pgrep -fl 'KeyPath.app/Contents' | grep -v Autoupdate; }
open -a /Applications/KeyPath.app; sleep 1
$PB press cmd+, --foreground >/dev/null 2>&1; sleep 2
press Advanced 2 || bad "no Advanced tab"
press settings-uninstall-keypath-button 2 || bad "no Uninstall button"
snap question
press uninstall-confirm-button 1 || bad "no question"
for _ in $(seq 1 30); do [ -d /Applications/KeyPath.app ] || [ -n "$(left)" ] || break; sleep 1; done
[ -d /Applications/KeyPath.app ] && bad "the app is still in Applications"
[ -n "$(left)" ] && { bad "still running"; left; }
/usr/bin/hidutil property --get UserKeyMapping | grep -q Src && bad "Caps Lock is still changed"
# macOS won't let the lab list Downloads, so look at it in Finder.
open ~/Downloads; sleep 2; on_screen '^KeyPath-Uninstall-Backup' | grep . || bad "no backup in Downloads"
[ -f ~/.config/keypath/CustomRules.json ] && bad "rules were left behind"
snap after
[ "$failed" = 0 ] && echo "uninstalled"
