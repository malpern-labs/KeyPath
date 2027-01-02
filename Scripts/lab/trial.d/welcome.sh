# First launch: through the welcome page to the permission page.
# shellcheck shell=bash
open -a /Applications/KeyPath.app; sleep 7
P=$(pgrep -f "KeyPath.app/Contents/MacOS/KeyPath$" | head -1); T="--pid $P"
clickid wizard-welcome-get-started; sleep 2
clickid wizard-accessibility-keypath-turn-on; sleep 3
pkill -9 -x "System Settings"; sleep 1
# "KeyPath wants to control this computer": the lab gives the permission itself.
at 720,372 2; pkill -9 -x "System Settings"; snap welcome
