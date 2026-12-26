"""render-pictures.sh against a stubbed test lane in a small git repository."""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci/render-pictures.sh"
REFS = "Tests/KeyPathSnapshotTests/__Snapshots__"


def case(result):
    return f"echo \"Test Case '-[KeyPathSnapshotTests.Easy testCard]' {result} (0.1 seconds).\" >> \"$KEYPATH_TEST_LOG\"\n"


CHANGED = 'mkdir -p "$SNAPSHOT_ARTIFACTS/Easy"; echo new > "$SNAPSHOT_ARTIFACTS/Easy/card.png"\n'
ADDED = f'echo first > "{REFS}/Easy/added.png"\n'


class RenderPictures(unittest.TestCase):
    def run_script(self, lane):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve() / "repo"
            (root / "Scripts/ci").mkdir(parents=True)
            shutil.copy(SCRIPT, root / "Scripts/ci")
            stub = root / "Scripts/test-lane.sh"
            stub.write_text(f"#!/bin/bash\n{lane}")
            stub.chmod(0o755)
            (root / REFS / "Easy").mkdir(parents=True)
            (root / REFS / "Easy/card.png").write_text("old\n")
            git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com"]
            for command in (["init", "-q"], ["add", "."], ["commit", "-qm", "base"]):
                subprocess.run([*git, *command], cwd=root, check=True)
            out = Path(directory) / "out"
            result = subprocess.run(
                ["bash", "Scripts/ci/render-pictures.sh", str(out)], cwd=root, capture_output=True, text=True,
                timeout=20, env={"PATH": "/usr/bin:/bin", "KEYPATH_TEST_LOG": str(root / "log")})
            return result, {str(p.relative_to(out)): p.read_text().strip() for p in out.rglob("*.png")}

    def test_changed_and_new_pictures_come_back_and_pass(self):
        result, pictures = self.run_script(case("failed") + CHANGED + ADDED + "exit 1\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(pictures, {"after/Easy/card.png": "new", "after/Easy/added.png": "first",
                                    "before/Easy/card.png": "old"})
        self.assertIn("2 pictures are new or different", result.stdout)

    def test_matching_pictures_pass_with_nothing_to_show(self):
        result, pictures = self.run_script(case("passed"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(pictures, {})

    def test_a_failure_without_a_picture_fails(self):
        self.assertEqual(self.run_script(case("failed") + "exit 1\n")[0].returncode, 1)

    def test_a_run_with_no_results_fails(self):
        self.assertEqual(self.run_script("exit 0\n")[0].returncode, 1)
        self.assertEqual(self.run_script(CHANGED + "exit 1\n")[0].returncode, 1)

    def test_a_timeout_fails_even_with_pictures(self):
        self.assertEqual(self.run_script(case("passed") + CHANGED + "exit 124\n")[0].returncode, 1)


if __name__ == "__main__":
    unittest.main()
