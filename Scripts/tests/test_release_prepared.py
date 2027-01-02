"""The real release.sh, preparing and publishing, in a throwaway repository.

Building, signing, installing, typing, GitHub and disk images are stand-ins that write down what
they were given. What is checked is which bytes go out, and that nothing does when it should not."""

import hashlib
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
PLIST = "Sources/KeyPathApp/Info.plist"
PUBLIC = "b" * 64
REAL = ("release.sh", "lib/release-prepared.sh", "lib/release-base.sh", "lib/worktree.sh", "lib/public-site.sh")

STAND_INS = {
    "Scripts/lib/xcode.sh": '''
keypath_use_selected_xcode() { DEVELOPER_DIR=/Xcode; }
keypath_xcode_version() { echo 27.3; }
keypath_xcode_looks_beta() { return 1; }
keypath_xcode_confirmed() { [ "${KEYPATH_CONFIRM_XCODE:-}" = "$1" ]; }''',
    "Scripts/lib/signing.sh": 'kp_staple_validate() { [ -d "$1" ]; }',
    "Scripts/lib/deploy-lock.sh": '''
keypath_acquire_deploy_lock() { touch "$FAKE/lock"; }
keypath_release_deploy_lock() { rm -f "$FAKE/lock"; }''',
    "Scripts/lib/deploy-app.sh": 'kp_deploy_bundle_to_applications() { echo "installed $(cat "$1/Contents/MacOS/KeyPath")" >>"$FAKE/log"; }',
    "Scripts/lib/sparkle.sh": '''
keypath_load_sparkle_private_key() { :; }
keypath_verify_sparkle_signing_identity() { [ -f "$1" ]; }
keypath_generate_release_appcast() { mkdir -p "$5"; echo "feed $2 $3 $(shasum -a 256 "$1" | cut -c1-64)" >"$5/appcast.xml"; }''',
    "Scripts/release-doctor.sh": "",
    "Scripts/release-picture-tests.sh": 'eval "${DURING_PICTURES:-}"',
    "Scripts/release-installed-checks.sh": 'echo "typed on $(cat "$1/Contents/MacOS/KeyPath")" >>"$FAKE/log"; eval "${DURING_TYPING:-}"',
    "Scripts/publish-website-help.sh": 'echo "help ${1:-all}" >>"$FAKE/log"',
    "Scripts/verify-public-release.sh": '[ ! -e "$FAKE/lock" ] || echo "still locked" >>"$FAKE/log"',
    # "$APP" is what the app is made of; "$DMG_APP" can put something else in the DMG.
    "build.sh": '''
[ "$SKIP_DEPLOY$SKIP_WEBSITE" = 11 ] || exit 9
rm -rf dist; mkdir -p dist/KeyPath.app/Contents/MacOS dist/KeyPath.app/Contents/Resources dist/sparkle
version=$(plutil -extract CFBundleShortVersionString raw Sources/KeyPathApp/Info.plist)
info=dist/KeyPath.app/Contents/Resources/BuildInfo.plist
plutil -create xml1 $info
plutil -insert CFBundleShortVersionString -string "$version" $info
plutil -insert CFBundleVersion -string "$(plutil -extract CFBundleVersion raw Sources/KeyPathApp/Info.plist)" $info
plutil -insert XcodeBuild -string 27C47 $info
plutil -insert GitCommit -string "$(git rev-parse --short HEAD)" $info
echo "${APP:-app one}" >dist/KeyPath.app/Contents/MacOS/KeyPath
ditto -c -k --keepParent dist/KeyPath.app "dist/sparkle/KeyPath-$version.zip"
[ -z "${DMG_APP:-}" ] || echo "$DMG_APP" >dist/KeyPath.app/Contents/MacOS/KeyPath
ditto -c -k --keepParent dist/KeyPath.app "dist/sparkle/KeyPath-$version.dmg"
echo feed >dist/sparkle/appcast.xml
eval "${DURING_BUILD:-}"''',
    "bin/hdiutil": '[ "$1" != attach ] || ditto -x -k "$6" "$5"',
    "bin/gh": '''
case "$1 $2" in
    "release view") echo "sha256:$PUBLIC" ;;
    "release create") echo "published $3 $(shasum -a 256 "$4" | cut -c1-64)" >>"$FAKE/log" ;;
    "pr create") echo https://example.com/pull/1 ;;
esac''',
}


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "repo"
        self.tap = self.root / "tap"
        self.git("init", "-q", "--bare", "-b", "master", str(self.root / "origin.git"), cwd=self.root)
        self.git("clone", "-q", str(self.root / "origin.git"), str(self.repo), cwd=self.root)
        for name in REAL:
            (self.repo / "Scripts" / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(SCRIPTS / name, self.repo / "Scripts" / name)
        for name, body in STAND_INS.items():
            path = self.root / name if name.startswith("bin/") else self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("#!/bin/bash\n" + body + "\n")
            path.chmod(0o755)
        (self.repo / "Scripts/check-held-rules.py").write_text("")
        (self.repo / PLIST).parent.mkdir(parents=True)
        (self.repo / PLIST).write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.8.9", "CFBundleVersion": "24"}))
        self.commit({"appcast.xml": "old feed", "CHANGELOG.md": "## [1.9.0]\nnew", ".gitignore": "dist/\n", "guides/a.md": "a"})
        self.git("push", "-q", "origin", "master", "master:gh-pages", "master:maint/1.9")
        self.git("branch", "gh-pages")
        self.git("init", "-q", "--bare", str(self.root / "tap.git"), cwd=self.root)
        self.git("clone", "-q", str(self.root / "tap.git"), str(self.tap), cwd=self.root)
        (self.tap / "Casks").mkdir()
        (self.tap / "Casks/keypath.rb").write_text('version "1.8.9"\nsha256 "x"\n')
        self.git("add", "-A", cwd=self.tap)
        self.git("commit", "-q", "-m", "cask", cwd=self.tap)
        self.git("push", "-q", "-u", "origin", "HEAD", cwd=self.tap)
        self.kept = self.root / "home/.local/state/keypath-release/1.9.0"
        self.head = self.git("rev-parse", "HEAD")

    def environment(self, **settings):
        return {"PATH": f"{self.root}/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.root / "home"), "FAKE": str(self.root),
                "PUBLIC": PUBLIC, "GIT_CONFIG_GLOBAL": "/dev/null", "KEYPATH_HOMEBREW_TAP": str(self.tap),
                "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                "GIT_COMMITTER_EMAIL": "t@example.com", "TMPDIR": str(self.root), **settings}

    def git(self, *arguments, cwd=None):
        return subprocess.run(["git", *arguments], cwd=cwd or self.repo, check=True, text=True, capture_output=True,
                              env=self.environment()).stdout.strip()

    def commit(self, files):
        for name, text in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "work")

    def release(self, *arguments, **settings):
        result = subprocess.run([str(self.repo / "Scripts/release.sh"), *arguments], cwd=self.repo, text=True, timeout=60,
                                capture_output=True, env=self.environment(**settings))
        result.told = result.stdout + result.stderr
        # However it ended, the checkout is as it was and nobody else is kept waiting.
        self.assertEqual(self.git("status", "--porcelain"), "", result.told)
        self.assertFalse((self.root / "lock").exists(), result.told)
        return result

    def prepare(self, **settings):
        result = self.release("--prepare", "1.9.0", **settings)
        self.assertEqual(result.returncode, 0, result.told)
        return result

    def publish(self, **settings):
        return self.release("--publish", "1.9.0", **{"KEYPATH_CONFIRM_XCODE": "27C47", **settings})

    def kept_sha(self):
        return hashlib.sha256((self.kept / "KeyPath-1.9.0.zip").read_bytes()).hexdigest()

    def trial(self, result="PASSED", commit=None, file=None, previous=PUBLIC):
        history = self.root / "home/.local/state/keypath-trial/history.tsv"
        history.parent.mkdir(parents=True, exist_ok=True)
        with open(history, "a") as lines:
            lines.write(f"2027-01-02 12:00:00\t{result}\tcommit {commit or self.head}\tfile {file or self.kept_sha()}\tfrom {previous}\n")

    def log(self):
        path = self.root / "log"
        return path.read_text().splitlines() if path.exists() else []

    def refused(self, told, **settings):
        result = self.publish(**settings)
        self.assertEqual(result.returncode, 1, result.told)
        self.assertIn(told, result.told)
        self.assertFalse([line for line in self.log() if line.startswith(("published", "help"))], result.told)
        self.assertEqual(self.git("ls-remote", "origin", "refs/tags/*", "refs/heads/release/*"), "", result.told)

    def test_the_tried_files_go_out_and_preparing_shows_nothing(self):
        told = self.prepare().told
        self.assertEqual(self.log(), [])
        self.assertEqual(self.git("ls-remote", "origin", "refs/tags/*", "refs/heads/release/*"), "")
        # The printed command names the file and commit that publishing will look for.
        self.assertIn(f"--zip {self.kept}/KeyPath-1.9.0.zip --commit {self.head}", told)
        self.trial()
        sha = self.kept_sha()
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.told)
        self.assertEqual(self.log(), ["installed app one", "typed on app one", "help all", f"published v1.9.0 {sha}"])
        self.assertEqual(self.git("show", "v1.9.0:appcast.xml"), f"feed 1.9.0 25 {sha}")
        self.assertIn("<string>1.9.0</string>", self.git("show", f"v1.9.0:{PLIST}"))
        self.assertEqual(self.git("rev-parse", "v1.9.0^"), self.head)
        self.assertIn('version "1.9.0"', self.git("show", "HEAD:Casks/keypath.rb", cwd=self.root / "tap.git"))

    def test_only_a_whole_passed_trial_of_this_file_counts(self):
        self.refused("is not prepared")
        self.prepare()
        self.refused("No whole trial has passed")
        self.trial(result="FAILED interrupted")
        self.trial(file="a" * 64)
        self.trial(commit="a" * 40)
        self.trial(previous="")
        self.trial(previous="c" * 64)  # not the version people have
        self.trial(previous=self.kept_sha())
        self.refused("No whole trial has passed")
        self.trial()
        self.refused("released Xcode", KEYPATH_CONFIRM_XCODE="27A1")
        for name in ("KeyPath-1.9.0.zip", "KeyPath-1.9.0.dmg", "Info.plist"):
            original = (self.kept / name).read_bytes()
            (self.kept / name).write_bytes(original + b"x")
            self.refused("is not the file that was prepared")
            (self.kept / name).write_bytes(original)
        self.assertEqual(self.publish().returncode, 0)

    def test_preparing_again_while_publishing_changes_nothing_that_goes_out(self):
        self.prepare()
        self.trial()
        sha = self.kept_sha()
        result = self.publish(DURING_TYPING=f'for f in "{self.kept}"/*; do echo other >"$f"; done')
        self.assertEqual(result.returncode, 0, result.told)
        self.assertIn(f"published v1.9.0 {sha}", self.log())
        self.assertIn('version "1.9.0"', self.git("show", "HEAD:Casks/keypath.rb", cwd=self.root / "tap.git"))

    def test_a_build_that_is_not_its_commit_is_never_kept(self):
        for during in ("echo more >>guides/a.md", "echo new >Sources/new.swift", "git commit -q --allow-empty -m moved"):
            with self.subTest(during=during):
                result = subprocess.run([str(self.repo / "Scripts/release.sh"), "--prepare", "1.9.0"], cwd=self.repo, text=True,
                                        capture_output=True, env=self.environment(DURING_BUILD=during))
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertFalse(self.kept.exists())
                self.git("reset", "-q", "--hard", self.head)
                self.git("clean", "-qfd")

    def test_failures_publish_nothing(self):
        self.prepare(DMG_APP="another app")
        self.trial()
        self.refused("The app in the DMG is not the one that was tried")
        self.prepare()
        self.trial()
        self.refused("Nothing was published", DURING_TYPING="exit 1")

    def test_master_may_move_on_but_not_to_another_release(self):
        self.prepare()
        self.trial()
        self.commit({"guides/a.md": "newer"})
        self.git("push", "-q", "origin", "master")
        self.refused(f"git checkout --detach {self.head}")
        later = self.git("rev-parse", "HEAD")
        self.commit({"appcast.xml": "another release"})
        self.git("push", "-q", "origin", "master")
        self.git("checkout", "-q", "--detach", self.head)
        self.refused("changed since 1.9.0 was prepared")
        self.git("push", "-q", "-f", "origin", f"{later}:master")
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.told)
        # The older guides of this build must not replace the newer ones.
        self.assertIn("help --only-offline-feed", self.log())
        self.assertNotIn("help all", self.log())

    def test_an_older_line_is_not_installed_here_and_leaves_the_website_guides(self):
        self.git("checkout", "-q", "-b", "maint/1.9", "origin/maint/1.9")
        self.prepare(KEYPATH_RELEASE_BASE="maint/1.9")
        self.trial(previous="c" * 64)
        self.refused("KEYPATH_RELEASE_TRIED_ON")
        result = self.publish(KEYPATH_RELEASE_TRIED_ON="a lab VM")
        self.assertEqual(result.returncode, 0, result.told)
        self.assertEqual(self.log(), [f"published v1.9.0 {self.kept_sha()}"])

    def test_the_step_and_version_must_be_named(self):
        for arguments in (("1.9.0",), ("--publish",), ("--prepare", "--publish", "1.9.0")):
            result = self.release(*arguments)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Usage", result.told)


if __name__ == "__main__":
    unittest.main()
