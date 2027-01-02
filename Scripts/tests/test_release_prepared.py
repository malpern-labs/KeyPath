"""lib/release-prepared.sh against throwaway repositories, and release.sh's two steps. No network, nothing built."""

import hashlib
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
PLIST = "Sources/KeyPathApp/Info.plist"
ZIP = "KeyPath-1.9.0.zip"


class ReleasePreparedTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "repo"
        self.git("init", "-q", "--bare", "-b", "master", str(self.root / "origin.git"), cwd=self.root)
        self.git("clone", "-q", str(self.root / "origin.git"), str(self.repo), cwd=self.root)
        self.commit({"appcast.xml": "1.8", PLIST: "23", "app.swift": "1.9"})
        self.git("push", "-q", "origin", "master")
        built = self.root / "built"
        built.mkdir()
        for name in (ZIP, "KeyPath-1.9.0.dmg", "appcast.xml"):
            (built / name).write_text(f"new {name}")
        (self.root / "bumped.plist").write_text("24")
        saved = self.call("release_prepared_save", "1.9.0", "24", "master", "27C47", str(built), str(self.root / "bumped.plist"))
        self.assertEqual(saved.returncode, 0, saved.stderr)
        self.prepared = self.root / "prepared/1.9.0"
        self.head = self.git("rev-parse", "HEAD")

    def git(self, *arguments, cwd=None):
        return subprocess.run(
            ["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", *arguments],
            cwd=cwd or self.repo, check=True, text=True, capture_output=True).stdout.strip()

    def commit(self, files):
        for name, text in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "work")

    def call(self, *arguments):
        return subprocess.run(
            ["bash", "-c", 'source "$0"; "$@"', str(SCRIPTS / "lib/release-prepared.sh"), *arguments],
            cwd=self.repo, text=True, capture_output=True,
            env={"PATH": "/usr/bin:/bin:/usr/sbin", "HOME": str(self.root), "GIT_CONFIG_GLOBAL": "/dev/null",
                 "KEYPATH_PREPARED_RELEASES": str(self.root / "prepared"),
                 "KEYPATH_TRIAL_HISTORY": str(self.root / "history.tsv")})

    def trial(self, result="PASSED", commit=None, contents=None, previous="from " + "b" * 64):
        digest = hashlib.sha256((contents or (self.prepared / ZIP).read_bytes())).hexdigest()
        with open(self.root / "history.tsv", "a") as history:
            history.write(f"2027-01-02 12:00:00\t{result}\tcommit {commit or self.head}\tfile {digest}\t{previous}\n")

    def test_only_the_file_that_passed_a_whole_trial_goes_out(self):
        refused = self.call("release_prepared_check", "1.9.0")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("No whole trial has passed", refused.stderr)
        # The command it prints must name the file and commit it will look for.
        self.assertIn(f"--zip {self.prepared / ZIP} --commit {self.head}", refused.stderr)

        self.trial(result="FAILED sending keys")
        self.trial(contents=b"another build")
        self.trial(commit="a" * 40)
        self.trial(previous="from ")  # no upgrade from the public version was tried
        self.assertEqual(self.call("release_prepared_check", "1.9.0").returncode, 1)

        self.trial()
        passed = self.call("release_prepared_check", "1.9.0")
        self.assertEqual(passed.returncode, 0, passed.stderr)

    def test_a_changed_file_is_refused_even_after_its_trial(self):
        self.trial()
        for name in (ZIP, "KeyPath-1.9.0.dmg", "appcast.xml", "Info.plist"):
            with self.subTest(name=name):
                original = (self.prepared / name).read_text()
                (self.prepared / name).write_text("changed")
                refused = self.call("release_prepared_check", "1.9.0")
                self.assertEqual(refused.returncode, 1)
                self.assertIn("is not the file that was prepared", refused.stderr)
                (self.prepared / name).write_text(original)
        self.assertEqual(self.call("release_prepared_check", "1.9.0").returncode, 0)

    def test_source_and_feed_must_still_match(self):
        self.trial()
        self.commit({"app.swift": "later work"})
        self.git("push", "-q", "origin", "master")
        refused = self.call("release_prepared_check", "1.9.0")
        self.assertIn(f"git checkout --detach {self.head}", refused.stderr)

        self.git("checkout", "-q", "--detach", self.head)
        self.assertEqual(self.call("release_prepared_check", "1.9.0").returncode, 0, "later work on master is fine")

        self.git("checkout", "-q", "master")
        self.commit({"appcast.xml": "another release"})
        self.git("push", "-q", "origin", "master")
        self.git("checkout", "-q", "--detach", self.head)
        self.assertIn("changed since 1.9.0 was prepared", self.call("release_prepared_check", "1.9.0").stderr)

    def test_preparing_again_replaces_the_build_and_its_trial(self):
        self.trial()
        built = self.root / "built"
        (built / ZIP).write_text("built again")
        self.call("release_prepared_save", "1.9.0", "24", "master", "27C47", str(built), str(self.root / "bumped.plist"))
        self.assertIn("No whole trial has passed", self.call("release_prepared_check", "1.9.0").stderr)

    def release(self, *arguments, **settings):
        return subprocess.run(
            [str(SCRIPTS / "release.sh"), *arguments], text=True, capture_output=True, timeout=60,
            env={"PATH": os.environ["PATH"], "HOME": str(self.root), **settings,
                 "KEYPATH_PREPARED_RELEASES": str(self.root / "nothing-prepared")})

    def test_release_refuses_before_it_changes_anything(self):
        for arguments, told in (
                (("1.9.0",), "Say which step"), (("--publish",), "Say which step"), (("--prepare", "--publish", "1.9.0"), "Usage"),
                (("--publish", "1.9.0"), "is not prepared")):
            with self.subTest(arguments=arguments):
                result = self.release(*arguments)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(told, result.stdout + result.stderr)

    def test_preparing_ends_before_anything_public(self):
        text = (SCRIPTS / "release.sh").read_text()
        prepare, publish = text.split("fi # --prepare", 1)
        self.assertIn("export SKIP_DEPLOY=1 SKIP_WEBSITE=1", prepare)
        self.assertTrue(prepare.rstrip().endswith("exit 0"))
        for public in ("git push", "gh release create", "publish-website-help.sh", "kp_deploy_bundle_to_applications"):
            self.assertNotIn(public, "\n".join(line for line in prepare.splitlines() if not line.lstrip().startswith(("#", "echo"))), public)
            self.assertIn(public, publish)
        # What goes out is what was kept, never something in dist/.
        self.assertNotIn("dist/", publish)
        self.assertNotIn("build.sh", publish)


if __name__ == "__main__":
    unittest.main()
