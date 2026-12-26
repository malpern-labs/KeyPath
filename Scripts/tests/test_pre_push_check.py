"""Exercise the pre-push checks in a throwaway checkout. Nothing is built."""
from contextlib import redirect_stdout
import importlib.util
from io import StringIO
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("pre_push_check", SCRIPTS / "pre-push-check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class StringCatalogTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.write("Scripts/l10n/strings-common.sh", 'L10N_MODULES="App Core"\n')
        self.write("Sources/App/View.swift", "one", 100)
        self.write("Sources/Core/Model.swift", "one", 100)
        self.calls = []

    def write(self, name, text="", at=None):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        if at:
            os.utime(path, (at, at))

    def built(self, at=200):
        self.write(f"{check.DEBUG}/App-t.build/arm64/View.stringsdata", at=at)
        self.write(f"{check.DEBUG}/Core-t.build/arm64/Model.stringsdata", at=at)

    def test_a_compiled_edit_that_changed_no_text_is_not_stale(self):
        self.built()
        self.write("Sources/App/View.swift", "two", 300)
        self.assertFalse(self.run_check()[0])
        self.write(f"{check.DEBUG}/App-t.build/arm64/View.d", at=400)
        self.assertTrue(self.run_check()[0])

    def run_check(self, changed="Sources/App/View.swift", new="", base=True):
        def run(root, *command):
            self.calls.append(command)
            if command[0] != "git":
                return True, "in sync"
            return {"merge-base": (base, "abc"), "diff": (True, changed),
                    "ls-files": (True, new)}[command[1]]
        return check.strings(self.root, run)

    def synced(self):
        return any("sync-strings" in command[0] for command in self.calls)

    def test_fresh_build_reaches_the_catalog_check(self):
        self.built()
        self.assertEqual(self.run_check(), (True, "in sync"))
        self.assertTrue(self.synced())

    def test_missing_build_fails(self):
        passed, output = self.run_check()
        self.assertFalse(passed)
        self.assertIn("no Debug build", output)
        self.assertFalse(self.synced())

    def test_source_newer_than_the_build_fails_and_is_named(self):
        self.built()
        self.write("Sources/Core/Model.swift", "two", 300)
        passed, output = self.run_check()
        self.assertFalse(passed)
        self.assertIn("Sources/Core/Model.swift", output)
        self.assertNotIn("View.swift", output)

    def test_file_the_build_never_saw_fails(self):
        self.built()
        self.write("Sources/App/Added.swift", "new", 50)
        passed, output = self.run_check(new="Sources/App/Added.swift")
        self.assertFalse(passed)
        self.assertIn("Added.swift", output)

    def test_no_swift_changes_need_no_build(self):
        passed, output = self.run_check(changed="Sources/App/Resources/icon.png")
        self.assertTrue(passed)
        self.assertTrue(output.startswith("skipped"))

    def test_catalog_edit_alone_is_checked(self):
        self.built()
        self.run_check(changed="Sources/App/Resources/Localizable.xcstrings")
        self.assertTrue(self.synced())

    def test_unknown_base_still_needs_a_build(self):
        self.assertFalse(self.run_check(changed="", base=False)[0])


class ReportTests(unittest.TestCase):
    def report(self, **checks):
        output = StringIO()
        with redirect_stdout(output):
            code = check.main(Path("/"), checks)
        return code, output.getvalue()

    def test_one_failure_fails_and_shows_its_output(self):
        code, output = self.report(good=lambda _: (True, "noise"), bad=lambda _: (False, "why"))
        self.assertEqual(code, 1)
        self.assertIn("❌ bad\n   why", output)
        self.assertNotIn("noise", output)

    def test_skips_are_shown(self):
        code, output = self.report(strings=lambda _: (True, "skipped: nothing changed"))
        self.assertEqual(code, 0)
        self.assertIn("skipped: nothing changed", output)

    def test_missing_tool_fails(self):
        self.assertFalse(check.run("/", "/no/such/tool")[0])


class FormattingTests(unittest.TestCase):
    def format(self, changed, base=True, mise="mise"):
        calls = []

        def run(root, *command):
            calls.append(command)
            return {"merge-base": (base, "abc"), "diff": (True, changed)}.get(command[1], (True, ""))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "Sources").mkdir()
            (root / "Tests").mkdir()
            (root / "Sources/Kept.swift").touch()
            result = check.formatting(root, run, lambda _: mise)
        return result, [call for call in calls if call[0] == "mise"]

    def test_only_changed_files_that_still_exist(self):
        _, (command,) = self.format("Sources/Kept.swift\nSources/Deleted.swift")
        self.assertIn("Sources/Kept.swift", command)
        self.assertNotIn("Sources/Deleted.swift", command)
        self.assertNotIn("Tests", command)

    def test_nothing_changed_skips_and_unknown_base_checks_everything(self):
        result, commands = self.format("")
        self.assertEqual((result[0], commands), (True, []))
        _, (command,) = self.format("", base=False)
        self.assertIn("Sources", command)
        self.assertIn("Tests", command)

    def test_missing_mise_fails(self):
        self.assertFalse(self.format("Sources/Kept.swift", mise=None)[0][0])


class HookTests(unittest.TestCase):
    def test_deleting_a_branch_skips_the_checks(self):
        with tempfile.TemporaryDirectory() as folder:
            env = {"PATH": "/usr/bin:/bin", "HOME": folder}
            subprocess.run(["git", "init", "-q", folder], check=True, env=env)
            scripts = Path(folder) / "Scripts"
            scripts.mkdir()
            (scripts / "pre-push-check.py").write_text("import sys; print('ran'); sys.exit(1)")
            for sha, code, text in [("0" * 40, 0, "skipping"), ("a" * 40, 1, "ran")]:
                done = subprocess.run(["bash", SCRIPTS / "pre-push-hook.sh"], cwd=folder, env=env,
                                      input=f"(delete) {sha} refs/heads/x {'b' * 40}\n",
                                      capture_output=True, text=True, timeout=30)
                self.assertEqual(done.returncode, code, done.stderr)
                self.assertIn(text, done.stdout)


if __name__ == "__main__":
    unittest.main()
