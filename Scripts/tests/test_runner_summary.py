"""Check the real runner's summary and exit policy with a fake SwiftPM process."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

RUNNER = Path(__file__).resolve().parents[1] / "run-tests-safe.sh"
PROGRESS = "[1/2] Testing Tests.Suite/testOne\n[2/2] Testing Tests.Suite/testTwo\n"


class RunnerSummary(unittest.TestCase):
    def run_fixture(self, log, code=0, *, prebuild=False, args="", calls=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "Scripts"
            lib = scripts / "lib"
            lib.mkdir(parents=True)
            shutil.copy(RUNNER, scripts)
            (root / "fixture.log").write_text(log)
            (root / "Suite.x").touch()  # Suite.* must stay a literal SwiftPM filter.
            # Stub the sourced helpers, including every toolchain and process lookup.
            (lib / "xcode.sh").write_text("""
keypath_use_selected_xcode() { :; }
swift() {
  printf '%s\\n' "$@" > "$1.args"
  if [ "$1" = build ]; then return 0; fi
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
                ["bash", "Scripts/run-tests-safe.sh"], cwd=root, text=True,
                capture_output=True, timeout=10, env={
                    "PATH": "/usr/bin:/bin", "HOME": directory, "TEST_HOME": directory,
                    "KEYPATH_TEST_PREBUILD": "1" if prebuild else "0", "SWIFT_TEST_ARGS": args, "KEYPATH_ALLOW_NONZERO_TEST_SUCCESS": "1",
                    "FIXTURE_EXIT": str(code),
                })
            self.assertEqual(result.returncode, code, result.stdout + result.stderr)
            if calls is not None:
                for phase in ("build", "test"):
                    path = root / f"{phase}.args"
                    if path.exists():
                        calls[phase] = path.read_text().splitlines()
            return result.stdout + result.stderr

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

    def test_empty_filter_is_not_reported_as_a_pass(self):
        output = self.run_fixture(
            "warning: No matching test cases were run\n"
            "✔ Test run with 0 tests in 0 suites passed after 0.01 seconds.\n")
        self.assertIn("no test results were recognized", output)
        self.assertNotIn("All tests passed", output)

    def test_progress_cannot_authorize_a_nonzero_exit(self):
        output = self.run_fixture("[1/2] Testing Tests.Suite/testOne\n", code=7)
        self.assertIn("Test run failed (exit 7", output)
