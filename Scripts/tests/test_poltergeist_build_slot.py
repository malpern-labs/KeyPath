import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[2]


class PoltergeistBuildSlotTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.checkout = Path(temporary.name)
        self.bin = self.checkout / "bin"
        self.scripts = self.checkout / "Scripts"
        self.trace = self.checkout / "trace"
        self.bin.mkdir()
        self.scripts.mkdir()
        shutil.copy2(
            REPO_ROOT / "Scripts/poltergeist-build-slot.sh",
            self.scripts / "poltergeist-build-slot.sh",
        )
        self.write_command(self.scripts / "quick-deploy.sh", 'printf "deploy\n" >> "$TRACE"')
        self.write_command(self.bin / "swift", 'printf "swift %s\n" "$*" >> "$TRACE"')
        config = json.loads((REPO_ROOT / "poltergeist.config.json").read_text())
        self.targets = {target["name"]: target for target in config["targets"]}

    @staticmethod
    def write_command(path, body):
        path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    def run_target(self, name, field):
        return subprocess.run(
            ["/bin/sh", "-c", self.targets[name][field]],
            cwd=self.checkout,
            env={"PATH": str(self.bin), "TRACE": str(self.trace)},
            capture_output=True,
            text=True,
            timeout=5,
        )

    def test_builds_and_tests_take_a_slot_when_available(self):
        self.write_command(
            self.bin / "build-slot",
            'test "$1" = --\nshift\nprintf "slot %s\\n" "$*" >> "$TRACE"\nexec "$@"',
        )
        for name, field in (("keypath", "buildCommand"), ("tests", "buildCommand"), ("tests", "testCommand")):
            result = self.run_target(name, field)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.trace.read_text().splitlines(),
            [
                "slot ./Scripts/quick-deploy.sh",
                "deploy",
                "slot swift build --build-tests",
                "swift build --build-tests",
                "slot swift test --skip-build",
                "swift test --skip-build",
            ],
        )

    def test_deploy_runs_directly_without_slot_tool(self):
        result = self.run_target("keypath", "buildCommand")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace.read_text(), "deploy\n")

    def test_slot_failure_is_returned_without_retrying_deploy(self):
        self.write_command(self.bin / "build-slot", "exit 75")
        result = self.run_target("keypath", "buildCommand")
        self.assertEqual(result.returncode, 75)
        self.assertFalse(self.trace.exists())
