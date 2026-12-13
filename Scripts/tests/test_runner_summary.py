"""Check the real runner's summary and exit policy with a fake SwiftPM process."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

RUNNER = Path(__file__).resolve().parents[1] / "run-tests-safe.sh"
PROGRESS = "[1/2] Testing Tests.Suite/testOne\n[2/2] Testing Tests.Suite/testTwo\n"


class RunnerSummary(unittest.TestCase):
    def run_fixture(self, log, code=0):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "Scripts"
            lib = scripts / "lib"
            lib.mkdir(parents=True)
            shutil.copy(RUNNER, scripts)
            (root / "fixture.log").write_text(log)
            # Stub the sourced helpers, including every toolchain and process lookup.
            (lib / "xcode.sh").write_text("""
keypath_use_selected_xcode() { :; }
swift() { cat fixture.log; return "$FIXTURE_EXIT"; }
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
                    "KEYPATH_TEST_PREBUILD": "0", "KEYPATH_ALLOW_NONZERO_TEST_SUCCESS": "1",
                    "FIXTURE_EXIT": str(code),
                })
            self.assertEqual(result.returncode, code, result.stdout + result.stderr)
            return result.stdout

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
