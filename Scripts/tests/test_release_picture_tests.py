"""release-picture-tests.sh against a stubbed test lane, and its place in release.sh."""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]


def case(suite, test, result):
    return f"Test Case '-[KeyPathSnapshotTests.{suite} {test}]' {result} (0.1 seconds)."


PICTURE = case("EasyViewSnapshotTests", "testCard", "passed")
PREVIEW = case("HomeRowTuningPreviewTests", "testRenderTuningSteps", "skipped")


class ReleasePictureTests(unittest.TestCase):
    def run_script(self, lines, lane_exit=0, env=None):
        with tempfile.TemporaryDirectory() as directory:
            scripts = Path(directory) / "Scripts"
            scripts.mkdir()
            shutil.copy(SCRIPTS / "release-picture-tests.sh", scripts)
            seen = Path(directory) / "seen"
            (Path(directory) / "lines").write_text("\n".join(lines) + "\n")
            lane = scripts / "test-lane.sh"
            lane.write_text(
                "#!/bin/bash\n"
                f'echo "$* filter=${{KEYPATH_TEST_FILTER:-}} record=${{SNAPSHOT_RECORD:-}}'
                f' excuse=${{KEYPATH_ALLOW_NONZERO_TEST_SUCCESS:-}}" > "{seen}"\n'
                f'cp "{directory}/lines" "$KEYPATH_TEST_LOG"\nexit {lane_exit}\n')
            lane.chmod(0o755)
            result = subprocess.run(
                ["bash", str(scripts / "release-picture-tests.sh")], capture_output=True, text=True,
                timeout=30, env={"PATH": "/usr/bin:/bin", **(env or {})})
            return result, seen.read_text().strip()

    def test_passes_when_the_pictures_ran(self):
        result, seen = self.run_script([PICTURE, PREVIEW])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1 picture tests passed", result.stdout)
        self.assertEqual(seen, "snapshot filter= record= excuse=")

    def test_a_failed_lane_stops_the_release(self):
        result, _ = self.run_script([PICTURE], lane_exit=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("failed", result.stderr)

    def test_a_skipped_picture_stops_the_release(self):
        result, _ = self.run_script([PICTURE, case("HardViewSnapshotTests", "testWizard", "skipped")])
        self.assertEqual(result.returncode, 1)
        self.assertIn("testWizard", result.stderr)

    def test_a_skip_printed_after_other_output_still_counts(self):
        result, _ = self.run_script([PICTURE, "noise" + case("HardViewSnapshotTests", "testWizard", "skipped")])
        self.assertEqual(result.returncode, 1)

    def test_no_picture_at_all_stops_the_release(self):
        for lines in ([], [PREVIEW], [case("MockFactoriesTests", "testData", "passed")]):
            with self.subTest(lines=lines):
                result, _ = self.run_script(lines)
                self.assertEqual(result.returncode, 1)
                self.assertIn("No picture test ran", result.stderr)

    def test_inherited_settings_cannot_narrow_or_excuse_the_run(self):
        _, seen = self.run_script([PICTURE], env={
            "KEYPATH_TEST_FILTER": "Nothing", "SNAPSHOT_RECORD": "1", "KEYPATH_ALLOW_NONZERO_TEST_SUCCESS": "1"})
        self.assertEqual(seen, "snapshot filter= record= excuse=")

    def test_pull_requests_check_pictures_before_reporting_success(self):
        workflow = (SCRIPTS.parent / ".github/workflows/ci.yml").read_text()
        lane = workflow.split("./Scripts/test-lane.sh full || rc=$?", 1)[1].split("TEST_STATUS=passed", 1)[0]
        self.assertIn('if [ "$rc" -eq 0 ] && [ "$GITHUB_EVENT_NAME" = pull_request ]; then', lane)
        self.assertIn("./Scripts/release-picture-tests.sh || rc=$?", lane)
        self.assertIn("test_output.release-pictures.txt", workflow)

    def test_release_always_runs_it_on_the_commit_it_builds(self):
        text = (SCRIPTS / "release.sh").read_text()
        call = text.index("if ! ./Scripts/release-picture-tests.sh; then")
        self.assertLess(text.rindex('release_base_guard "$RELEASE_BASE"'), call)
        self.assertLess(call, text.index('echo "🔨 Building release..."'))


if __name__ == "__main__":
    unittest.main()
