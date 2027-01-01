import os
import subprocess
import tempfile
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "lib/worktree.sh"


class WorktreeForBranchTests(unittest.TestCase):
    def find(self, branch):
        """Run it as the release scripts do, against a git that lists more than a pipe holds."""
        with tempfile.TemporaryDirectory() as folder:
            listing = Path(folder) / "list"
            listing.write_text("".join(
                f"worktree /work/tree {n}\nHEAD {n:040}\nbranch refs/heads/b{n}\n\n" for n in range(5000)
            ))
            git = Path(folder) / "git"
            git.write_text(f'#!/bin/bash\nexec /bin/cat "{listing}"\n')
            git.chmod(0o755)
            return subprocess.run(
                ["/bin/bash", "-c", f'set -euo pipefail; source "{LIB}"; found=$(kp_worktree_for_branch {branch}); echo "[$found]"'],
                env={**os.environ, "PATH": f"{folder}:/usr/bin:/bin"}, capture_output=True, text=True,
            )

    def test_finding_the_first_of_many_does_not_stop_the_script(self):
        result = self.find("b0")
        self.assertEqual((result.returncode, result.stdout), (0, "[/work/tree 0]\n"))

    def test_a_branch_with_no_folder_is_empty(self):
        result = self.find("none")
        self.assertEqual((result.returncode, result.stdout), (0, "[]\n"))


if __name__ == "__main__":
    unittest.main()
