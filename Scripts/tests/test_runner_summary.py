"""Check the real runner's summary and exit policy with a fake SwiftPM process."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

RUNNER = Path(__file__).resolve().parents[1] / "run-tests-safe.sh"
PROGRESS = "[1/2] Testing Tests.Suite/testOne\n[2/2] Testing Tests.Suite/testTwo\n"


class RunnerSummary(unittest.TestCase):
    def run_fixture(self, log, code=0, *, prebuild=False, args="", calls=None, runner="run-tests-safe.sh",
                    expect=None, **settings):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "Scripts"
            lib = scripts / "lib"
            lib.mkdir(parents=True)
            shutil.copy(RUNNER, scripts)
            if runner != RUNNER.name:
                shutil.copy(RUNNER.with_name(runner), scripts)
            (root / "fixture.log").write_text(log)
            (root / "Suite.x").touch()  # Suite.* must stay a literal SwiftPM filter.
            # Stub the sourced helpers, including every toolchain and process lookup.
            (lib / "xcode.sh").write_text("""
keypath_use_selected_xcode() { :; }
swift() {
  printf '%s\\n' "$@" > "$1.args"
  if [ "$1" = build ]; then echo "${FIXTURE_BUILD:-}"; return 0; fi
  cat fixture.log
  return "$FIXTURE_EXIT"
}
pgrep() { return 1; }
kill() { return 1; }
date() { echo 100; }
""")
            (lib / "test-bridge.sh").write_text("keypath_prepare_test_bridge() { :; }\n")
            (lib / "build-cache.sh").write_text("keypath_prepare_build_cache() { :; }\n")
            (lib / "test-deadline.sh").write_text("keypath_wait_for_test_deadline() { return 1; }\n")
            result = subprocess.run(
                ["bash", f"Scripts/{runner}"], cwd=root, text=True,
                capture_output=True, timeout=30, env={
                    "PATH": "/usr/bin:/bin", "HOME": directory, "TEST_HOME": directory,
                    "KEYPATH_TEST_PREBUILD": "1" if prebuild else "0", "SWIFT_TEST_ARGS": args, "KEYPATH_ALLOW_NONZERO_TEST_SUCCESS": "1",
                    "FIXTURE_EXIT": str(code), **settings,
                })
            self.assertEqual(result.returncode, code if expect is None else expect, result.stdout + result.stderr)
            if calls is not None:
                for phase in ("build", "test"):
                    path = root / f"{phase}.args"
                    if path.exists():
                        calls[phase] = path.read_text().splitlines()
            return result.stdout + result.stderr

    def test_shared_local_full_defaults(self):
        for runner in ("run-tests-safe.sh", "test-full.sh", "test-lane.sh"):
            with self.subTest(runner=runner):
                calls = {}
                output = self.run_fixture(PROGRESS, runner=runner, calls=calls)
                self.assertIn("Timeout: 1200s", output)
                self.assertEqual(calls["test"][-3:], ["--parallel", "--num-workers", "4"])

    def test_focused_and_ci_keep_short_default(self):
        for settings in (dict(KEYPATH_TEST_FILTER="Suite"), dict(TEST_FILTER="Suite"),
                         dict(args="--filter=Suite"), dict(args="--skip Suite"),
                         dict(KEYPATH_TEST_LANE="unit"), dict(CI="true")):
            with self.subTest(settings=settings):
                calls = {}
                output = self.run_fixture(PROGRESS, calls=calls, **settings)
                self.assertIn("Timeout: 240s", output)
                self.assertNotIn("--parallel", calls["test"])

    def test_full_preserves_explicit_runner_settings(self):
        calls = {}
        output = self.run_fixture(PROGRESS, args="--no-parallel", TIMEOUT_SECONDS="730", calls=calls)
        self.assertIn("Timeout: 730s", output)
        self.assertIn("--no-parallel", calls["test"])
        self.assertNotIn("--parallel", calls["test"])

    def test_recording_keeps_serial_execution(self):
        calls = {}
        self.run_fixture(PROGRESS, calls=calls, SNAPSHOT_RECORD="1")
        self.assertNotIn("--parallel", calls["test"])

    def test_prebuild_receives_only_compiler_pairs(self):
        calls = {}
        args = "--parallel -Xswiftc -D --filter Suite.* -Xswiftc FIXTURE --skip Other"
        self.run_fixture(PROGRESS, prebuild=True, args=args, calls=calls)
        build, test = calls["build"], calls["test"]
        self.assertIn("--build-tests", build)
        self.assertEqual(build[-4:], ["-Xswiftc", "-D", "-Xswiftc", "FIXTURE"])
        self.assertEqual(build.count("-Xswiftc"), 2)
        for flag in ("--parallel", "--filter", "--skip", "--skip-build"):
            self.assertNotIn(flag, build)
        self.assertIn("--skip-build", test)
        self.assertEqual(test[-len(args.split()):], args.split())

    def test_single_phase_keeps_compiler_arguments(self):
        calls = {}
        self.run_fixture(PROGRESS, args="--parallel -Xswiftc -DFIXTURE", calls=calls)
        self.assertNotIn("build", calls)
        self.assertNotIn("--skip-build", calls["test"])
        self.assertEqual(calls["test"][-3:], ["--parallel", "-Xswiftc", "-DFIXTURE"])

    def test_dangling_compiler_argument_rejected_before_swift(self):
        for args in ("--parallel -Xswiftc", "-Xswiftc -DFIRST -Xswiftc", "-Xswiftc -Xswiftc -DSECOND"):
            with self.subTest(args=args):
                calls = {}
                output = self.run_fixture("", code=64, prebuild=True, args=args, calls=calls)
                self.assertIn("compiler argument after -Xswiftc", output)
                self.assertEqual(calls, {})

    def test_parallel_progress_is_not_a_pass_count(self):
        output = self.run_fixture(PROGRESS)
        self.assertIn("2 parallel XCTest cases listed", output)
        self.assertNotIn(" passed)", output)

    def test_mixed_output_keeps_counts_separate(self):
        output = self.run_fixture(
            PROGRESS + '✔ Test "Example" passed after 0.01 seconds.\n'
            '✔ Suite "PermissionOracle Fast/Test Mode" passed after 0.01 seconds.\n'
            '􁁛  Test "Alternate glyph" passed after 0.01 seconds.\n'
            '✔ Test run with 1 test in 1 suite passed after 0.01 seconds.\n'
            '✔ Test run with 0 tests in 0 suites passed after 0.01 seconds.\n')
        self.assertIn("2 parallel XCTest cases listed", output)
        self.assertIn("Explicit pass records: 2", output)

    def test_serial_pass_records_keep_their_count(self):
        output = self.run_fixture("Test Case '-[Suite testOne]' passed (0.01 seconds).\n")
        self.assertIn("All tests passed (1 passed)", output)

    def test_a_run_that_skipped_everything_fails_and_names_the_skips(self):
        for skip in ("Test Case '-[Tests.Suite testOne]' skipped (0.001 seconds).", "➜ Test testOne() skipped."):
            with self.subTest(skip=skip):
                output = self.run_fixture(skip + "\n✔ Test run with 1 test in 1 suite passed after 0.01 seconds.\n", expect=1)
                self.assertIn(skip, output)
                self.assertIn("was skipped", output)
                self.assertNotIn("All tests passed", output)

    def test_a_run_without_results_fails(self):
        for log in ("", "warning: No matching test cases were run\n"
                        "✔ Test run with 0 tests in 0 suites passed after 0.01 seconds.\n"):
            with self.subTest(log=log):
                output = self.run_fixture(log, expect=1)
                self.assertIn("no test results were recognized", output)
                self.assertIn("exit=1", output)
                self.assertNotIn("All tests passed", output)

    def test_compiler_warning_fails_a_local_run_as_it_does_in_ci(self):
        warning = "Tests/A.swift:3:5: warning: call to main actor-isolated method"
        output = self.run_fixture(PROGRESS, prebuild=True, expect=1, FIXTURE_BUILD=warning)
        self.assertIn(warning, output)
        self.run_fixture(PROGRESS, prebuild=True, FIXTURE_BUILD=warning, KEYPATH_TEST_ENFORCE_CLEAN_SUMMARY="0")
        self.run_fixture(PROGRESS, prebuild=True, FIXTURE_BUILD="Build complete!")

    def test_progress_cannot_authorize_a_nonzero_exit(self):
        output = self.run_fixture("[1/2] Testing Tests.Suite/testOne\n", code=7)
        self.assertIn("Test run failed (exit 7", output)
