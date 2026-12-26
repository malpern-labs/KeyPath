"""Exercise argument handling without preparing a bridge or starting Swift."""
import pathlib
import shutil
import subprocess
import tempfile
import unittest

SCRIPTS = pathlib.Path(__file__).resolve().parents[1]


class RunnerArguments(unittest.TestCase):
    def test_rejects_unused_arguments_before_toolchain_setup(self):
        with tempfile.TemporaryDirectory() as directory:
            # Copy only the entry points. No toolchain helpers exist in this fixture.
            runners = ("run-tests-safe.sh", "test-full.sh")
            for runner in runners:
                shutil.copy(SCRIPTS / runner, directory)
            for runner in runners:
                for args in (["--parallel"], ["--filter", "SampleTests"], [""]):
                    with self.subTest(runner=runner, args=args):
                        result = subprocess.run(
                            ["bash", runner, *args], cwd=directory, capture_output=True,
                            text=True, timeout=30, env={"PATH": "/usr/bin:/bin"})
                        self.assertEqual(result.returncode, 64, result.stderr)
                        self.assertIn("SWIFT_TEST_ARGS", result.stderr)
                        self.assertIn("KEYPATH_TEST_FILTER", result.stderr)
