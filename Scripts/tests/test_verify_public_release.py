"""verify-public-release.sh with every network, disk image and signing tool faked."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "verify-public-release.sh"
TRIES = 6
FAKES = {
    "curl": """out=
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift;; http*) url=$1;; esac; shift; done
case "$url" in
  *.dmg) [ -z "$NO_DOWNLOAD" ] || exit 22; echo image > "$out" ;;
  *keypath.rb) echo "sha256 $CASK_SHA" ;;
  */offline-help/9.9.9/manifest.json) echo '  "appVersion": "'$HELP'",' ;;
  *github.io*) echo "https://github.com/malpern-labs/KeyPath/releases/download/v$SITE/KeyPath-$SITE.dmg" ;;
  *appcast.xml) echo x >> "$STATE/feed"
    [ "$(wc -l < "$STATE/feed")" -gt "${FEED_LATE:-0}" ] && echo "<sparkle:shortVersionString>9.9.9</x>" ;;
esac; true""",
    "hdiutil": """[ "$1" = attach ] || { echo detached >&2; echo x > "$STATE/detached"; exit 0; }
while [ $# -gt 0 ]; do [ "$1" = -mountpoint ] && m=$2; shift; done
mkdir -p "$m/KeyPath.app"; ln -s /Applications "$m/Applications"; echo x > "$m/.DS_Store"
[ -n "$PLAIN" ] || echo x > "$m/.background.tiff" """,
    "shasum": "[ -f \"$3\" ] && echo 'abc123  file'",
    "codesign": "exit 0",
    "spctl": "exit ${GATEKEEPER:-0}",
    "sleep": "echo x >> \"$STATE/sleeps\"",
}


class VerifyPublicRelease(unittest.TestCase):
    def verify(self, *args, **options):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, body in FAKES.items():
                (root / name).write_text(f"#!/bin/bash\n{body}\n")
                (root / name).chmod(0o755)
            plist = root / "PlistBuddy"
            plist.write_text("#!/bin/bash\necho 9.9.9\n")
            plist.chmod(0o755)
            script = root / "verify.sh"
            source = SCRIPT.read_text()
            # The real 120 tries start about 900 processes, which took over 40 seconds on a busy Mac.
            self.assertEqual(source.count("RETRIES=120"), 1)
            script.write_text(source.replace("RETRIES=120", f"RETRIES={TRIES}")
                              .replace("/usr/libexec/PlistBuddy", str(plist)))
            result = subprocess.run(
                ["bash", str(script), "9.9.9", *args], capture_output=True, text=True, timeout=40,
                env={"PATH": f"{root}:{os.environ['PATH']}", "STATE": directory, "TMPDIR": directory,
                     "SITE": "9.9.9", "HELP": "9.9.9", "CASK_SHA": "abc123", "PLAIN": "", "NO_DOWNLOAD": "", **options})
            sleeps = root / "sleeps"
            self.sleeps = len(sleeps.read_text().splitlines()) if sleeps.exists() else 0
            self.detached = (root / "detached").exists()
            return result

    def test_passes_when_everything_is_public(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("❌", result.stdout)
        self.assertTrue(self.detached)

    def test_names_each_thing_that_is_wrong(self):
        for options, label in (
            ({"PLAIN": "1"}, "Branded installer window"),
            ({"SITE": "9.9.8"}, "Website offers it"),
            ({"HELP": ""}, "Help for this version"),
            ({"CASK_SHA": "other"}, "Homebrew has the same file"),
            ({"GATEKEEPER": "3"}, "Signed and notarized"),
            ({"FEED_LATE": "99"}, "Update feed offers it"),
        ):
            with self.subTest(label=label):
                result = self.verify(**options)
                self.assertEqual(result.returncode, 1)
                self.assertEqual([x for x in result.stdout.splitlines() if x.startswith("❌")], [f"❌ {label}"])

    def test_failed_download_cannot_pass_the_homebrew_check(self):
        result = self.verify(NO_DOWNLOAD="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("❌ Homebrew has the same file", result.stdout)

    def test_wait_keeps_trying_until_the_feed_catches_up(self):
        result = self.verify("--wait", FEED_LATE="2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_wait_has_one_budget_and_never_retries_a_bad_download(self):
        result = self.verify("--wait", PLAIN="1", SITE="9.9.8", CASK_SHA="other", FEED_LATE="99")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.sleeps, TRIES)
        self.verify("--wait", PLAIN="1")
        self.assertEqual(self.sleeps, 0)


if __name__ == "__main__":
    unittest.main()
