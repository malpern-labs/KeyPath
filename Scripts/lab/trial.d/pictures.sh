# Loaded before every `trial do` script, inside the virtual Mac.
# shellcheck shell=bash
rm -rf /tmp/trial-pictures; mkdir /tmp/trial-pictures
snap() { $PB see --mode screen --no-elements --path "/tmp/trial-pictures/$1.png" >/dev/null 2>&1; }
at() { $PB click --at "$1" --global --foreground 2>&1 | grep -iE 'error|fail'; sleep "${2:-2}"; }
send_pictures() {
    cd /tmp/trial-pictures || return
    for f in *.png; do [ -f "$f" ] && sips -Z 1600 -s format jpeg "$f" --out "${f%.png}.jpg" >/dev/null 2>&1 && rm "$f"; done
    ls ./*.jpg >/dev/null 2>&1 || return 0
    echo TRIAL-PICTURES; tar cf - ./*.jpg | base64
}
