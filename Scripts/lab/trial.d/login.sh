# Turn on Launch at login in Settings, then quit. macOS reopens apps that were open before a restart, sometimes even ones
# that had quit, so that is switched off here. Only KeyPath's own setting can then bring it back.
# shellcheck shell=bash
failed=0
defaults write com.apple.loginwindow TALLogoutSavesState -bool false
defaults write com.apple.loginwindow LoginwindowLaunchesRelaunchApps -bool false
switch() { $PB see --mode screen --json 2>/dev/null | /usr/bin/jq -r '[.data.ui_elements[]|select(.identifier=="settings-launch-at-login-toggle")]|.[0]|"\(.value // .title // "?")"'; }
open -a /Applications/KeyPath.app
$PB press cmd+, --foreground >/dev/null 2>&1; sleep 2
press General 2 || failed=1
[ "$(switch)" = 1 ] || press settings-launch-at-login-toggle 3 || failed=1
[ "$(switch)" = 1 ] || { failed=1; echo "LAUNCH AT LOGIN IS NOT ON"; }
snap login
on_screen 'settings-launch-at-login-(error|approval)' | grep . && failed=1
$PB menu click $T --path "KeyPath > Quit KeyPath" 2>&1 | grep -iE 'error|fail'
for _ in $(seq 1 20); do pgrep -x KeyPath >/dev/null || break; sleep 1; done
if pgrep -x KeyPath >/dev/null; then echo "STILL RUNNING"; failed=1; elif [ "$failed" = 0 ]; then echo "launch at login is on, and KeyPath is quit"; fi
