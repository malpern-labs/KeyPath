"""The installed-app check must always give the user their own rules back."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'qa-installed-app.py'

# A stand-in for keypath-cli whose rules are one file in the private home.
FAKE_CLI = r"""#!/bin/bash
R="$HOME/.config/keypath"
answer() { echo "{\"data\": $1}"; }
[[ "$FAIL" != "$1 $2" ]] || { echo '{"error": {"message": "fake failure"}}' >&2; exit 3; }
# The engine does not answer the first changes it is asked to load: KeyPath has just started.
if [[ " $* " == *" --apply "* && $(cat "$HOME/starting" 2>/dev/null || echo 0) -gt 0 ]]; then
  echo $(( $(cat "$HOME/starting") - 1 )) > "$HOME/starting"
  echo '{"error": {"message": "Could not connect to Kanata TCP server"}}' >&2; exit 3
fi
case "$1 $2" in
  status*) answer '{"state": "running"}' ;;
  "settings list") answer "[{\"name\": \"hint-delay\", \"value\": \"$(cat "$HOME/hint")\"}]" ;;
  "settings set") echo "${3#hint-delay=}" > "$HOME/hint"; answer '{}' ;;
  "rule add") echo "$3" >> "$R/CustomRules.json"
    echo 'beh_base_d (tap-hold beh_base_k (tap-dance' > "$R/keypath.kbd"; answer '{}' ;;
  "pack list") answer '[]' ;;
  "config backup") cp -R "$R" "$4"; answer '{}' ;;
  "config restore") rm -r "$R"; cp -R "$3" "$R"; answer '{}' ;;
  *) answer '{}' ;;
esac
"""


class InstalledAppCheckTests(unittest.TestCase):
    def test_rules_come_back_whatever_fails(self):
        cases = (
            # what fails, a key already in use, exit status, text the user sees
            ('', 'f1', 0, 'Your rules are back'),
            ('rule add', 'f1', 1, 'Your rules are back'),
            ('service reload', 'f1', 1, 'keypath-cli service reload failed'),
            ('config restore', 'f1', 70, 'YOUR RULES MAY HAVE CHANGED'),
            ('', 'j', 75, 'Nothing was checked'),
            # The engine answers on the third try, as it does just after a restart.
            ('starting', 'f1', 0, 'New rules reach the running engine'),
        )
        for fail, key, status, text in cases:
            with self.subTest(fail=fail, key=key), tempfile.TemporaryDirectory() as temp:
                home = Path(temp)
                folder = home / '.config/keypath'
                cli = home / 'KeyPath.app/Contents/MacOS/keypath-cli'
                for path, content in ((folder / 'CustomRules.json', 'mine'), (folder / 'keypath.kbd', '(defsrc\n  ;; j\n  %s caps\n)' % key),
                                      (home / 'hint', '500'), (cli, FAKE_CLI),
                                      (home / 'starting', '2' if fail == 'starting' else '0')):
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(content)
                cli.chmod(0o755)
                result = subprocess.run(
                    ['python3', str(SCRIPT), '--now', '--app', str(home / 'KeyPath.app')], timeout=30,
                    env=dict(PATH=os.environ['PATH'], HOME=temp, FAIL=fail),
                    capture_output=True, text=True)
                output = result.stdout + result.stderr
                self.assertEqual(result.returncode, status, output)
                self.assertIn(text, output)
                # The backup stays only when the rules could not be put back.
                backup = home / '.local/state/keypath/installed-check-backup'
                self.assertEqual(backup.exists(), status == 70, output)
                self.assertEqual(((backup if status == 70 else folder) / 'CustomRules.json').read_text(), 'mine')


if __name__ == '__main__':
    unittest.main()
