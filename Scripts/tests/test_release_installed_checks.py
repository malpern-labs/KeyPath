"""release-installed-checks.sh against a stand-in for the installed-app check, its
place in release.sh, and the evidence a typing failure leaves behind."""

import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
TYPED = "✅ Checked with real key presses: 8 steps"
LEASE = "cbx_0123456789ab"


class ReleaseInstalledCheckTests(unittest.TestCase):
    def run_script(self, lines=(TYPED,), check_exit=0, installed_cli="cli", version=None,
                   lease=None, virtual=("", 0)):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "Scripts"
            scripts.mkdir()
            shutil.copy(SCRIPTS / "release-installed-checks.sh", scripts)
            for app, cli in (("built", "cli"), ("installed", installed_cli)):
                binaries = root / app / "Contents" / "MacOS"
                binaries.mkdir(parents=True)
                (binaries / "KeyPath").write_text("app")
                (binaries / "keypath-cli").write_text(cli)
                if version:
                    (binaries.parent / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": version}))
            check = scripts / "qa-installed-app.py"
            check.write_text(
                "#!/bin/bash\n"
                f'echo "$*" > "{root}/seen"\n'
                + "".join(f"echo '{line}'\n" for line in lines)
                + f"exit {check_exit}\n")
            check.chmod(0o755)
            (scripts / "lab").mkdir()
            typing = scripts / "lab" / "virtual-typing-check.py"
            typing.write_text(f"#!/bin/bash\necho \"$*\"\necho '{virtual[0]}'\nexit {virtual[1]}\n")
            typing.chmod(0o755)
            environment = {"PATH": "/usr/bin:/bin", **({"KEYPATH_TYPING_LEASE": lease} if lease else {})}
            result = subprocess.run(
                ["bash", str(scripts / "release-installed-checks.sh"), str(root / "built"), str(root / "installed")],
                capture_output=True, text=True, timeout=30, env=environment)
            seen = (root / "seen").read_text().strip() if (root / "seen").exists() else None
            return result, seen, root

    def test_passes_when_the_installed_build_was_typed_on(self):
        result, seen, root = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(seen, f"--app {root}/installed --typing --now")

    def test_refuses_unless_this_build_was_really_typed_on(self):
        cases = (
            # what the check printed, its exit, the installed CLI, what the person is told
            ((TYPED,), 1, "cli", "failed its check (exit 1)"),
            (("⚠️  Nothing was checked: someone is using this Mac",), 75, "cli", "failed its check (exit 75)"),
            (("✅ Your rules are back and remapping is running (0s)",), 0, "cli", "No key was pressed"),
            ((TYPED,), 0, "an older cli", "is not the build being released"),
        )
        for lines, check_exit, installed_cli, told in cases:
            with self.subTest(told=told):
                result, seen, _ = self.run_script(lines, check_exit, installed_cli)
                self.assertEqual(result.returncode, 1)
                self.assertIn(told, result.stderr)
                # Another build is never typed on: its result would be taken for this one's.
                self.assertEqual(seen is None, installed_cli != "cli")

    def test_a_virtual_mac_can_stand_in_for_the_test_keyboard(self):
        other = "✅ Your rules are back and remapping is running (0s)"
        typed = "✅ Checked with virtual key presses: 1100 letters, none lost"
        for check_exit, virtual, virtual_exit, passes in (
                (0, typed, 0, True), (1, typed, 0, False), (0, typed, 1, False), (0, "✅ The lease is ready (0s)", 0, False)):
            with self.subTest(check_exit=check_exit, virtual=virtual, virtual_exit=virtual_exit):
                result, seen, root = self.run_script((other,), check_exit, lease=LEASE, virtual=(virtual, virtual_exit))
                self.assertEqual(result.returncode == 0, passes, result.stderr)
                self.assertNotIn("--typing", seen)
                if passes:
                    self.assertIn("No physical keyboard was used", result.stdout)
                    # It types on the build being released, not on whatever the virtual Mac had.
                    self.assertIn(f"--app {root}/built --lease {LEASE}", result.stdout)

    def test_no_version_may_go_out_untyped(self):
        other = "✅ Your rules are back and remapping is running (0s)"
        for version in ("1.7.0", "1.8.0"):
            result, seen, _ = self.run_script((other,), 0, version=version)
            self.assertEqual(result.returncode, 1)
            self.assertIn("--typing", seen)

    def test_release_tries_the_build_before_it_publishes_anything(self):
        text = (SCRIPTS / "release.sh").read_text()
        tried = text.index('./Scripts/release-installed-checks.sh "$TRIED_APP"')
        self.assertLess(text.index("kp_deploy_bundle_to_applications"), tried)
        for publishing in ('\ngit tag "v${VERSION}"', '\ngit push -q --atomic origin "$RELEASE_BRANCH"',
                           '\ngh release create "v${VERSION}"', "git push -q origin gh-pages", "./Scripts/publish-website-help.sh\n"):
            self.assertLess(tried, text.index(publishing), publishing)
        # An older line is not installed here, so someone must say where it was tried,
        # and before anything is installed.
        self.assertLess(text.index('[ -z "${KEYPATH_RELEASE_TRIED_ON:-}" ]; then'),
                        text.index("kp_deploy_bundle_to_applications"))

    def test_the_check_says_it_typed_only_when_it_did(self):
        text = (SCRIPTS / "qa-installed-app.py").read_text()
        said = text.index("print('✅ Checked with real key presses")
        self.assertIn("if arguments.typing:", text[said - 200:said])
        # After the rules are restored, so a failed step never reaches it.
        self.assertLess(text.index("step('Your rules are back and remapping is running'"), said)

    def test_a_typing_failure_keeps_what_arrived_and_the_log(self):
        with tempfile.TemporaryDirectory() as home:
            logs = Path(home) / "Library/Logs/KeyPath"
            logs.mkdir(parents=True)
            (logs / "keypath-debug.log").write_text("engine saw every key")
            program = (
                "import importlib.machinery, importlib.util, sys\n"
                "loader = importlib.machinery.SourceFileLoader('qa', sys.argv[1])\n"
                "qa = importlib.util.module_from_spec(importlib.util.spec_from_loader('qa', loader))\n"
                "loader.exec_module(qa)\n"
                "capture = {'focused': True, 'received': 'a kid', 'pressedKeyCodes': [], 'activeModifiers': 0,\n"
                "           'repeatEvents': 0, 'events': [{'key': 'a'}]}\n"
                "qa.check_capture(dict(capture, received='a kind'), 'a kind')\n"
                "try:\n    qa.check_capture(capture, 'a kind')\n"
                "except qa.Failure as failure:\n    print(failure)\n")
            result = subprocess.run(
                ["/usr/bin/python3", "-B", "-c", program, str(SCRIPTS / "qa-installed-app.py")],
                capture_output=True, text=True, timeout=30, env={"PATH": "/usr/bin:/bin", "HOME": home})
            self.assertIn("received 'a kid'", result.stdout, result.stderr)
            kept = sorted(path.name for path in (logs / "typing-check").glob("*/*"))
            self.assertEqual(kept, ["capture.json", "keypath-debug.log"])
            folder = next((logs / "typing-check").iterdir())
            self.assertIn(str(folder), result.stdout)
            self.assertIn('"key": "a"', (folder / "capture.json").read_text())


if __name__ == "__main__":
    unittest.main()
