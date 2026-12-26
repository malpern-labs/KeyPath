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


class RuleAndLintTestsTests(unittest.TestCase):
    RULES = "Sources/KeyPathRulesCore/Rules.swift"
    LINT = "Tests/KeyPathTests/Lint/WordingTests.swift"
    BINARY = f"{check.PRODUCTS}/KeyPathTests.xctest/Contents/MacOS/KeyPathTests"
    COPY = f"{check.PRODUCTS}/KeyPath_KeyPathRulesCore.bundle/Contents/Resources/rule-collection-catalog.json"
    OBJECT = f"{check.DEBUG}/KeyPathRulesCore-t.build/arm64/Rules.o"
    PASSED = "Test Suite 'PerRuleOptionCoverageTests' passed\nTest Suite 'WordingTests' passed"

    def check(self, edits, changed=RULES, result=(True, PASSED)):
        """The result, and whether tests ran, in a checkout built at 200 and then edited."""
        files = {self.RULES: ("rules", 100), check.CATALOG: ("[]", 100), self.COPY: ("[]", 200),
                 check.RULE_TEST: ("final class PerRuleOptionCoverageTests: XCTestCase {", 100),
                 self.LINT: ("final class WordingTests: XCTestCase {", 100),
                 self.OBJECT: ("", 200), self.BINARY: ("", 210)}
        for target, source in [("KeyPathRulesCore-t", self.RULES), ("KeyPathTests-p", check.RULE_TEST),
                               ("KeyPathTests-p", self.LINT)]:
            files[f"{check.DEBUG}/{target}.build/arm64/{Path(source).stem}.stringsdata"] = ("", 200)
        commands = []

        def run(root, *command):
            commands.append(command)
            return {"merge-base": (True, "abc"), "diff": (True, changed), "ls-files": (True, "")}.get(command[1], result)
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            for name, file in {**files, **edits}.items():
                if file:
                    (root / name).parent.mkdir(parents=True, exist_ok=True)
                    (root / name).write_text(file[0])
                    os.utime(root / name, (file[1], file[1]))
            passed, output = check.rule_and_lint_tests(root, run)
        return passed, output, [command for command in commands if "xctest" in command]

    def test_a_current_build_runs_both_sets_away_from_the_real_home(self):
        for changed in (self.RULES, check.CATALOG, self.LINT):
            passed, _, (command,) = self.check({}, changed)
            self.assertTrue(passed)
            self.assertIn("KeyPathTests.PerRuleOptionCoverageTests,KeyPathTests.WordingTests", command)
            self.assertFalse(any(word == f"HOME={Path.home()}" for word in command))
        # App code is read as it is now, so it needs no new build.
        self.assertTrue(self.check({"Sources/KeyPathAppKit/View.swift": ("new", 300)}, "Sources/KeyPathAppKit/View.swift")[0])
        passed, output, commands = self.check({self.BINARY: None}, "guides/packs.md")
        self.assertEqual((passed, output[:7], commands), (True, "skipped", []))

    def test_a_missing_or_old_build_fails_and_runs_nothing(self):
        for name, file, says in [
            (self.BINARY, None, "no test build"),
            (self.RULES, ("new", 300), self.RULES),
            (self.LINT, ("final class WordingTests: XCTestCase {", 300), self.LINT),
            ("Tests/KeyPathTests/Lint/NewTests.swift", ("final class NewTests: XCTestCase {", 50), "NewTests.swift"),
            (check.CATALOG, ("[{}]", 100), check.CATALOG),
            (self.OBJECT, ("", 300), "last build of the app"),
        ]:
            with self.subTest(says):
                passed, output, commands = self.check({name: file})
                self.assertEqual((passed, commands), (False, []))
                self.assertIn(says, output)
                self.assertIn("run-tests-safe.sh", output)

    def test_failures_are_named_and_tests_that_did_not_run_fail(self):
        for result, says in [((False, "noise\na.swift:1: error: wrong word"), "a.swift:1: error: wrong word"),
                             ((True, "Test Suite 'WordingTests' passed"), "PerRuleOptionCoverageTests"),
                             ((True, "Executed 0 tests"), "WordingTests")]:
            passed, output, _ = self.check({}, result=result)
            self.assertFalse(passed)
            self.assertIn(says, output)
            self.assertNotIn("noise", output)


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
