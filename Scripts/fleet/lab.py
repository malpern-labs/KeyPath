"""Reuse a trusted signed KeyPath archive on the Mini's existing daily guest."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

REQUIREMENT = ('identifier "com.keypath.KeyPath" and anchor apple generic and '
               'certificate 1[field.1.2.840.113635.100.6.2.6] exists and '
               'certificate leaf[field.1.2.840.113635.100.6.1.13] exists and '
               'certificate leaf[subject.OU] = X2RKZ5TG99')


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def read(path):
    obj = json.loads(path.read_bytes())
    require(isinstance(obj, dict), "expected a JSON object")
    return obj


def verify(commit, source, archive, run):
    require(re.fullmatch("[a-f0-9]{40}", commit) and source.get("commit") == commit
            and source.get("dirty") is False, "expected clean source at requested commit")
    require(digest(archive) == source.get("archiveSHA256"), "archive mismatch")
    root = archive.parent / "extracted"
    run(["/usr/bin/ditto", "-x", "-k", str(archive), str(root)], check=True)
    app = root / "KeyPath.app"
    require(list(root.iterdir()) == [app] and not app.is_symlink(), "unexpected archive contents")
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", "-R", "=" + REQUIREMENT,
         str(app)], check=True)
    require(digest(app / "Contents/MacOS/KeyPath") == source.get("executableSHA256"),
            "executable mismatch")
    embedded = plistlib.loads((app / "Contents/Resources/BuildInfo.plist").read_bytes())["GitCommit"]
    require(isinstance(embedded, str) and re.fullmatch("[a-f0-9]{8,40}", embedded)
            and commit.startswith(embedded), "embedded commit mismatch")


def handoff(args, home, run):
    source = read(args.source_identity)
    with tempfile.TemporaryDirectory() as directory:
        # Use private snapshots so another build cannot overwrite the files after verification.
        archive = Path(directory) / "KeyPath.zip"
        identity = Path(directory) / "source.json"
        shutil.copyfile(args.installer, archive)
        identity.write_text(json.dumps(source))
        verify(args.commit, source, archive, run)
        if args.check_only:
            return
        session = args.session
        lease = args.expect_lease
        state = home / ".local/state/vm-lab/keypath-daily"
        require(lease and re.fullmatch("cbx_[0-9a-f]{12}", lease)
                and session and session.parent == state and not session.is_symlink()
                and re.fullmatch("session-[a-z0-9_]+", session.name)
                and read(state / "active.json").get("directory") == session.name
                and (session / "lease").read_text().strip() == lease
                and (session / "approval.json").is_file(), "expected owned active daily lease")
        # vm-lab checks the live boot, current executable and runtime under its own lock.
        # It skips replacement if the same archive is already installed.
        run([str(home / ".local/bin/vm-lab"), "--host", "malpern@localhost", "keypath",
             "daily", "--ready-only", "--expect-lease", lease, "--installer", str(archive),
             "--source-identity", str(identity)], check=True)
        result = read(session / "build.json")
        require(result.get("verified") is True and result.get("lease") == lease
                and all(result.get(k) == source[k] for k in ("archiveSHA256", "executableSHA256")),
                "daily build receipt mismatch")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--installer", type=Path, required=True)
    parser.add_argument("--source-identity", type=Path, required=True)
    parser.add_argument("--session", type=Path)
    parser.add_argument("--expect-lease")
    parser.add_argument("--check-only", action="store_true", help="verify the archive without VM access")
    args = parser.parse_args()
    try:
        handoff(args, Path.home(), subprocess.run)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"lab handoff failed: {exc}\n")
    print("Verified signed archive" if args.check_only else "Verified daily guest build", args.commit)


if __name__ == "__main__":
    main()
