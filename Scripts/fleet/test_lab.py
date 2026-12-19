"""No live signing, VM access, or machine state."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
import uuid

if __package__:
    from . import lab
else:
    import lab


class HandoffTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        state = self.home / ".local/state/vm-lab/keypath-daily"
        session = state / ("session-" + uuid.uuid4().hex)
        session.mkdir(parents=True)
        lease = "cbx_" + uuid.uuid4().hex[:12]
        (session / "lease").write_text(lease)
        (session / "approval.json").write_text("{}")
        (state / "active.json").write_text(json.dumps(dict(directory=session.name)))
        archive = self.home / "app.zip"
        archive.write_bytes(b"example")
        self.source = dict(commit="a" * 40, dirty=False, archiveSHA256=lab.digest(archive),
                           executableSHA256=lab.digest(archive))
        self.args = argparse.Namespace(session=session, expect_lease=lease, check_only=False,
                                       installer=archive, source_identity=self.home / "source.json",
                                       commit=self.source["commit"])
        self.receipt = dict(self.source, verified=True, lease=lease)
        self.calls = []
        self.embedded = "a" * 8
        self.valid = True

    def simulate(self, argv, check):
        self.assertTrue(check)
        self.calls.append(Path(argv[0]).name)
        if self.calls[-1] == "ditto":
            contents = Path(argv[-1]) / "KeyPath.app/Contents"
            (contents / "MacOS").mkdir(parents=True)
            (contents / "Resources").mkdir()
            (contents / "MacOS/KeyPath").write_bytes(b"example")
            (contents / "Resources/BuildInfo.plist").write_bytes(
                plistlib.dumps(dict(GitCommit=self.embedded)))
        elif self.calls[-1] == "codesign":
            self.assertIn("=" + lab.REQUIREMENT, argv)
            if not self.valid:
                raise subprocess.CalledProcessError(1, argv)
        else:
            self.assertEqual(argv[1:8], ["--host", "malpern@localhost", "keypath", "daily",
                                         "--ready-only", "--expect-lease", self.args.expect_lease])
            (self.args.session / "build.json").write_text(json.dumps(self.receipt))

    def execute(self):
        self.args.source_identity.write_text(json.dumps(self.source))
        lab.handoff(self.args, self.home, self.simulate)

    def test_handoff(self):
        self.execute()
        self.assertEqual(self.calls, ["ditto", "codesign", "vm-lab"])

    def test_offline(self):
        self.args.check_only = True
        self.args.session = self.args.expect_lease = None
        self.execute()
        self.assertEqual(self.calls, ["ditto", "codesign"])

    def test_mismatch_before_swap(self):
        for key in self.source:
            original = self.source[key]
            self.source[key] = "wrong"
            with self.assertRaises(ValueError):
                self.execute()
            self.source[key] = original
        self.embedded = "b" * 8
        with self.assertRaises(ValueError):
            self.execute()
        self.assertNotIn("vm-lab", self.calls)

    def test_invalid_signature(self):
        self.valid = False
        with self.assertRaises(subprocess.CalledProcessError):
            self.execute()
        self.assertNotIn("vm-lab", self.calls)

    def test_wrong_lease(self):
        self.args.expect_lease = "cbx_" + uuid.uuid4().hex[:12]
        with self.assertRaises(ValueError):
            self.execute()
        self.assertNotIn("vm-lab", self.calls)

    def test_bad_receipt_never_retries(self):
        self.receipt["executableSHA256"] = "wrong"
        with self.assertRaises(ValueError):
            self.execute()
        self.assertEqual(self.calls.count("vm-lab"), 1)


if __name__ == "__main__":
    unittest.main()
