#!/usr/bin/env python3
"""Run the quick checks CI runs, before a push. Takes seconds; builds and tests nothing.

Exit 0 when every check passed or did not apply, 1 when one failed or could not run.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEBUG = ".build/out/Intermediates.noindex/KeyPath.build/Debug"
BUILD = "Run a Debug build first: build-slot swift build"


def run(root, *command):
    """Return (passed, output). A tool that is missing or hangs is a failure."""
    try:
        done = subprocess.run(command, cwd=root, text=True, errors="replace", timeout=120,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except (OSError, subprocess.TimeoutExpired) as error:
        return False, f"could not run {command[0]}: {error}"
    return done.returncode == 0, done.stdout.strip()


def catalog_modules(root):
    text = (root / "Scripts/l10n/strings-common.sh").read_text()
    return re.search(r'^L10N_MODULES="([^"]+)"', text, re.M)[1].split()


def changed_files(root, folders, suffixes=(".swift",), run=run):
    """Files that differ from origin/master, or None when git cannot say."""
    ok, base = run(root, "git", "merge-base", "origin/master", "HEAD")
    if not ok:
        return None
    tracked, changed = run(root, "git", "diff", "--name-only", base, "--", *folders)
    listed, new = run(root, "git", "ls-files", "--others", "--exclude-standard", "--", *folders)
    if not (tracked and listed):
        return None
    return [name for name in (changed + "\n" + new).splitlines() if name.endswith(suffixes)]


def stale_sources(root, modules):
    """Swift files the last Debug build did not compile in their current form."""
    stale = []
    for module in modules:
        # The compiler leaves .stringsdata alone when an edit changed no text, but
        # rewrites the .d file beside it each time it compiles the source.
        built = {path.stem: max(file.stat().st_mtime for file in (path, path.with_suffix(".d")) if file.exists())
                 for path in (root / DEBUG / f"{module}-t.build").rglob("*.stringsdata")}
        stale += [str(path.relative_to(root))
                  for path in sorted((root / "Sources" / module).rglob("*.swift"))
                  if path.stat().st_mtime > built.get(path.stem, 0)]
    return stale


def strings(root, run=run):
    modules = catalog_modules(root)
    folders = [f"Sources/{module}" for module in modules]
    if changed_files(root, folders, (".swift", ".xcstrings"), run) == []:
        return True, "skipped: no Swift or catalog changes against origin/master"
    if not (root / DEBUG).is_dir():
        return False, f"no Debug build in this checkout. {BUILD}"
    stale = stale_sources(root, modules)
    if stale:
        more = f" and {len(stale) - 5} more" if len(stale) > 5 else ""
        return False, (f"the Debug build is older than {', '.join(stale[:5])}{more}, "
                       f"so new text would be missed. {BUILD}")
    return run(root, "./Scripts/l10n/sync-strings.sh", "--check")


def formatting(root, run=run, which=shutil.which):
    changed = changed_files(root, ["Sources", "Tests"], run=run)
    if changed is None:
        changed = ["Sources", "Tests"]
    files = [name for name in changed if (root / name).exists()]
    if not files:
        return True, "skipped: no Swift changes against origin/master"
    # mise picks the version pinned in mise.toml.
    if not which("mise"):
        return False, "mise is not installed, so the pinned SwiftFormat cannot run"
    return run(root, "mise", "x", "--", "swiftformat", *files, "--lint", "--quiet")


CHECKS = {
    "No sleeps in tests": lambda root: run(root, "bash", "Scripts/lint-no-sleep.sh"),
    "Accessibility identifiers": lambda root: run(root, sys.executable, "Scripts/check-accessibility.py"),
    "String catalog": strings,
    "SwiftFormat": formatting,
}


def main(root=ROOT, checks=CHECKS):
    with ThreadPoolExecutor() as pool:
        results = dict(zip(checks, pool.map(lambda check: check(root), checks.values())))
    for name, (passed, output) in results.items():
        note = f" ({output})" if passed and output.startswith("skipped") else ""
        print(f"{'✅' if passed else '❌'} {name}{note}")
        if not passed:
            print("\n".join("   " + line for line in output.splitlines()[-40:]))
    return 0 if all(passed for passed, _ in results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
