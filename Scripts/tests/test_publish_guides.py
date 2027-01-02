"""publish-guides.sh against throwaway repositories, with gh and the builder stubbed."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "publish-guides.sh"
CORE = "Sources/KeyPathRulesCore"
BANNER = "Sources/KeyPathAppKit/Resources/header-banner.png"
BUILDER = """import pathlib, sys
args = sys.argv
if "--publish-root" in args:
    root = pathlib.Path(args[args.index("--publish-root") + 1])
    root.mkdir(parents=True, exist_ok=True)
    (root / "manifest.json").write_text(args[args.index("--app-version") + 1] if "--app-version" in args else "new feed")
"""


class PublishGuidesTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "repo"
        self.origin = self.root / "origin.git"
        self.gh_log = self.root / "gh.log"
        stubs = self.root / "bin"
        stubs.mkdir()
        gh = stubs / "gh"
        gh.write_text(f'#!/bin/sh\necho "$@" >> "{self.gh_log}"\nexit "${{GH_EXIT:-0}}"\n')
        gh.chmod(0o755)
        self.env = {
            "PATH": f"{stubs}:{os.environ['PATH']}",
            "HOME": str(self.root),
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }

        self.git("init", "-q", "--bare", str(self.origin), cwd=self.root)
        self.git("init", "-q", "-b", "gh-pages", str(self.repo), cwd=self.root)
        self.git("remote", "add", "origin", str(self.origin))
        self.write("guides/a.md", "old")
        self.write("offline-help/manifest.json", "released feed")
        self.commit()
        self.git("push", "-q", "origin", "gh-pages")

        self.git("checkout", "-q", "-b", "master")
        for path in ("guides/a.md", "docs.md", "images/help/a.jpg", "getting-started/a.md",
                     "migration/a.md", BANNER):
            self.write(path, "new")
        self.write("Scripts/build-offline-help.py", BUILDER)
        self.write(".gitignore", ".worktrees/\n.build/\n")
        shutil.copy(SCRIPT, self.repo / "Scripts/publish-guides.sh")
        for name in ("Scripts/check-held-rules.py", f"{CORE}/HeldRules.swift", f"{CORE}/RuleCollectionModels.swift",
                     f"{CORE}/Resources/rule-collection-catalog.json"):
            self.write(name, (SCRIPT.parents[1] / name).read_text())
        for name in ("CHANGELOG.md", "README.md", "release-notes/a.html", "_includes/a.html"):
            self.write(name, "new")
        (self.repo / "Scripts/lib").mkdir()
        shutil.copy(SCRIPT.parent / "lib/public-site.sh", self.repo / "Scripts/lib")
        self.commit()

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.repo, env=self.env, check=True,
                              capture_output=True, text=True).stdout

    def write(self, path, text):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "fixture")

    def publish(self, *args, **env):
        return subprocess.run(["/bin/bash", str(self.repo / "Scripts/publish-guides.sh"), *args],
                              cwd=self.repo, env={**self.env, **env}, capture_output=True, text=True)

    def published(self, path):
        return self.git("--git-dir", str(self.origin), "show", f"gh-pages:{path}")

    def test_publishes_guides_and_rebuilds_site_without_touching_released_feed(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.published("guides/a.md"), "new")
        self.assertEqual(self.published("offline-help/manifest.json"), "released feed")
        self.assertEqual(self.gh_log.read_text().strip(),
                         "workflow run keypath-docs.yml -R malpern/malpern.github.io")

    def test_offline_feed_flag_replaces_feed_and_still_accepts_guide_names(self):
        result = self.publish("--offline-feed", "a.md")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.published("guides/a.md"), "new")
        self.assertEqual(self.published("offline-help/manifest.json"), "new feed")

    def test_a_release_can_name_its_version_and_leave_the_guides(self):
        """The release's own number is not in the checkout yet; its app asks for Help by that number."""
        elsewhere = self.root / "elsewhere"
        self.git("worktree", "add", "-q", str(elsewhere), "gh-pages")
        self.env |= {"KEYPATH_HELP_VERSION": "9.9.9", "KEYPATH_GHPAGES_WORKTREE": str(elsewhere)}
        result = self.publish("--only-offline-feed")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.published("offline-help/manifest.json"), "9.9.9")
        self.assertEqual(self.published("guides/a.md"), "old")

    def test_a_guide_to_a_held_rule_is_not_published(self):
        self.write("guides/a.md", "Turn on **Window Manager\nShortcuts**")
        self.commit()
        result = self.publish()
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("guides/a.md:1", result.stderr)
        self.assertEqual(self.published("guides/a.md"), "old")

    def test_failed_rebuild_request_keeps_the_publish_and_prints_the_command(self):
        result = self.publish(GH_EXIT="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.published("guides/a.md"), "new")
        self.assertIn("gh workflow run keypath-docs.yml -R malpern/malpern.github.io", result.stdout)


if __name__ == "__main__":
    unittest.main()
