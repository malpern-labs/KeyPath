# What is saved and on, in lines that can be compared.
# shellcheck shell=bash
C=/Applications/KeyPath.app/Contents/MacOS/keypath-cli; D=~/.config/keypath
echo "version $(defaults read /Applications/KeyPath.app/Contents/Info CFBundleShortVersionString)"
echo "service $($C service status 2>&1 | grep -oE '"state" : "[a-z]*"' | cut -d'"' -f4)"
echo "rules $($C rule list 2>&1 | grep -c '"input"')"
echo "on $($C collection list 2>&1 | tr -d '\n' | sed 's/{/\n{/g' | grep '"isEnabled" : true' | grep -oE '"name" : "[^"]*"' | cut -d'"' -f4 | sort | tr '\n' ';')"
echo "layers $($C layer list 2>&1 | grep -oE '"(name|id)" : "[^"]*"' | cut -d'"' -f4 | sort -u | tr '\n' ' ')"
for f in RuleCollections CustomRules AppKeymaps installed-packs; do [ -f "$D/$f.json" ] && echo "$f $(shasum -a 256 <"$D/$f.json" | cut -c1-12)"; done
echo "config $(shasum -a 256 <"$D/keypath.kbd" | cut -c1-12)"
