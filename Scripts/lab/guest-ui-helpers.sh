# Guest-side helpers for driving KeyPath's UI with Peekaboo 4 in a vm-lab guest.
# Sourced inside the guest (not run on the host). See
# docs/testing/remote-installer-lab.md, "Driving KeyPath Settings in a guest".
# shellcheck shell=bash disable=SC2086,SC2046,SC2034
PB=/Users/keypathqa/.local/share/vm-lab/peekaboo-4.9.10/peekaboo-macos-universal/peekaboo
C=/Applications/KeyPath.app/Contents/MacOS/keypath-cli
P=$(pgrep -f "KeyPath.app/Contents/MacOS/KeyPath$" | head -1); T="--pid $P"
seej() { if [ -n "$W" ]; then $PB see $T --window-title "$W" --json 2>&1; else $PB see $T --json 2>&1; fi; }
eid() { seej | /usr/bin/awk -v I="\"identifier\" : \"$1\"" '/^ *\{ *$/{id="";ok=0} /"id" : "elem_/{id=$0} index($0,I){ok=1} /^ *\},? *$/{if(ok&&id!=""){print id; exit}}' | /usr/bin/sed 's/.*"\(elem_[0-9]*\)".*/\1/'; }
val() { seej | /usr/bin/awk -v I="\"identifier\" : \"$1\"" '/^ *\{ *$/{v="";ok=0} /"value" :/{v=$0} index($0,I){ok=1} /^ *\},? *$/{if(ok){print v; exit}}' | /usr/bin/sed 's/^ *//'; }
clickid() { e=$(eid $1); echo "click $1 ($e): $($PB click --on $e $T 2>&1 | tail -1 | cut -c1-140)"; sleep 1; }
scrolldown() { $PB move --at ${2:-700,300} --global --foreground >/dev/null 2>&1; $PB scroll --direction down --amount $1 --foreground >/dev/null 2>&1; sleep 1; }
scrollup() { $PB move --at ${2:-700,300} --global --foreground >/dev/null 2>&1; $PB scroll --direction up --amount $1 --foreground >/dev/null 2>&1; sleep 1; }
labels() { seej | /usr/bin/grep -E '"(label|identifier|value|message)"' | /usr/bin/grep -v '"group"\|scroll area\|close button\|zoom button\|minimize button\|"toolbar"' | /usr/bin/sed 's/^ *//' | /usr/bin/awk '!s[$0]++' | head -${1:-60}; }
st() { echo "[$1] enabled=$(defaults read com.keypath.KeyPath KeyPath.GlobalHotkey.Enabled 2>/dev/null || echo unset) overlayVisible=$(defaults read com.keypath.KeyPath LiveKeyboardOverlay.isVisible 2>/dev/null)"; }
hk() { $PB press cmd+alt+k --foreground >/dev/null 2>&1; sleep 2; }
menu() { $PB menu click $T --path "$1" >/dev/null 2>&1; sleep 2; }
wins() { $PB window list $T 2>&1 | /usr/bin/grep -E '^ *\[' | tr -d '\n'; echo; }
dids() { $PB dialog list $T --json 2>&1 | /usr/bin/grep -E 'Candidate window IDs|"window_id"' | /usr/bin/sed 's/[^0-9, ]//g' | tr ',' ' ' | xargs; }
dcount() { n=$(dids | wc -w | tr -d ' '); echo $n; }
lg() { grep -E "ActionDispatcher" ~/Library/Logs/KeyPath/keypath-debug.log | tail -${1:-1} | cut -c28-200; }
pw() { for w in $(dids); do $PB dialog list --window-id $w --json 2>&1 | /usr/bin/grep -q '"Always Allow"' && echo $w; done | head -1; }
prompts() { [ -n "$(pw)" ] && echo 1 || echo 0; }
dlg() { w=$(pw); [ -z "$w" ] && { echo "no prompt"; return; }; $PB dialog click --button "$1" --window-id $w 2>&1 | tail -1 | cut -c1-120; sleep 2; }
# Anything on the screen, by identifier or by its whole label: the on-screen keyboard, its panel, menus and questions, which
# `clickid` can't see. A container can carry the same name as the button inside it, so the smallest match is the one meant.
screen_center() {
    $PB see --mode screen --json 2>/dev/null | /usr/bin/jq -r --arg n "$1" '[.data.ui_elements[] | select(.identifier == $n or .label == $n)]
        | sort_by(.bounds.width * .bounds.height) | .[0] // empty | .bounds | "\(.x + .width / 2 | floor),\(.y + .height / 2 | floor)"'
}
# press <name> [seconds to wait afterwards]. Waits a few seconds for it to appear, and fails if it never does.
press() {
    local where i
    for i in 1 2 3 4 5; do where=$(screen_center "$1"); [ -n "$where" ] && break; sleep 1; done
    [ -n "$where" ] || { echo "NOT ON SCREEN: $1"; return 1; }
    $PB click --at "$where" --global --foreground 2>&1 | grep -iE 'error|fail'
    echo "pressed $1 at $where"; sleep "${2:-2}"
}
on_screen() { $PB see --mode screen --json 2>/dev/null | /usr/bin/jq -r '.data.ui_elements[] | [.identifier, .label] | map(select(. != null and . != "")) | unique | join(" | ")' | grep -iE "${1:-.}" | sort -u; }
