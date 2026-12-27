"""lib/release-base.sh against throwaway repositories: no network, no real remote."""

import subprocess
import tempfile
import unittest
from pathlib import Path

LIBRARY = Path(__file__).resolve().parents[1] / "lib" / "release-base.sh"
PLIST = "Sources/KeyPathApp/Info.plist"


class ReleaseBaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "repo"
        self.git(None, "init", "-q", "--bare", "-b", "master", str(self.root / "origin.git"))
        self.git(None, "clone", "-q", str(self.root / "origin.git"), str(self.repo))
        self.commit({"appcast.xml": "1.6.0", PLIST: "17", "app.swift": "1.6"}, "1.6.0")
        self.git(self.repo, "push", "-q", "origin", "master")
        # The maintenance line leaves master here and gets a fix of its own.
        self.git(self.repo, "checkout", "-q", "-b", "maint/1.6")
        self.commit({"fix.swift": "fix"}, "fix")
        self.git(self.repo, "push", "-q", "origin", "maint/1.6")

    def git(self, directory, *arguments):
        command = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                   "-c", "commit.gpgsign=false", *arguments]
        return subprocess.run(command, cwd=directory, check=True, text=True,
                              capture_output=True).stdout.strip()

    def commit(self, files, message):
        for name, text in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-q", "-m", message)

    def on_master(self, files, push=True):
        self.git(self.repo, "checkout", "-q", "master")
        self.commit(files, "master work")
        if push:
            self.git(self.repo, "push", "-q", "origin", "master")

    def call(self, function, *arguments):
        script = 'source "$0"; "$@"'
        return subprocess.run(
            ["bash", "-c", script, str(LIBRARY), function, *arguments], cwd=self.repo, text=True,
            capture_output=True,
            env={"PATH": "/usr/bin:/bin", "HOME": str(self.root), "GIT_AUTHOR_NAME": "t",
                 "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                 "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_CONFIG_GLOBAL": "/dev/null"})

    def test_guard_accepts_only_the_pushed_base_and_protects_masters_feed(self):
        cases = [
            # name, base, what happens first, HEAD for the release, accepted
            ("master as pushed", "master", lambda: None, "master", True),
            ("master with an unpushed commit", "master",
             lambda: self.on_master({"app.swift": "local"}, push=False), "master", False),
            ("maintenance branch as pushed", "maint/1.6", lambda: None, "maint/1.6", True),
            ("maintenance release from another branch", "maint/1.6", lambda: None, "master", False),
            ("master moved on elsewhere", "maint/1.6",
             lambda: self.on_master({"app.swift": "1.7"}), "maint/1.6", True),
            ("master changed its feed since the branch left", "maint/1.6",
             lambda: self.on_master({"appcast.xml": "1.7.0"}), "maint/1.6", False),
            ("master changed its version since the branch left", "maint/1.6",
             lambda: self.on_master({PLIST: "19"}), "maint/1.6", False),
        ]
        for name, base, before, head, accepted in cases:
            with self.subTest(name):
                self.setUp()
                before()
                self.git(self.repo, "checkout", "-q", head)
                result = self.call("release_base_guard", base)
                self.assertEqual(result.returncode == 0, accepted, result.stderr)

    def test_master_gets_the_feed_and_version_and_none_of_the_maintenance_work(self):
        self.on_master({"app.swift": "1.7"})
        self.git(self.repo, "checkout", "-q", "maint/1.6")
        self.commit({"appcast.xml": "1.6.1", PLIST: "18"}, "release 1.6.1")
        release = self.git(self.repo, "rev-parse", "HEAD")
        self.git(self.repo, "fetch", "-q", "origin")

        result = self.call("release_appcast_branch", "1.6.1", release)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "release/v1.6.1-appcast")
        pushed = "origin/release/v1.6.1-appcast"
        self.git(self.repo, "fetch", "-q", "origin")
        changed = self.git(self.repo, "diff", "--name-only", "origin/master", pushed).split()
        self.assertEqual(sorted(changed), sorted(["appcast.xml", PLIST]))
        self.assertEqual(self.git(self.repo, "show", f"{pushed}:appcast.xml"), "1.6.1")
        self.assertEqual(self.git(self.repo, "show", f"{pushed}:app.swift"), "1.7")
        self.assertEqual(self.git(self.repo, "rev-parse", f"{pushed}~1"),
                         self.git(self.repo, "rev-parse", "origin/master"))


if __name__ == "__main__":
    unittest.main()
