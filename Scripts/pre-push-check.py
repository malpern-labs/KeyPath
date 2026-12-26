#!/usr/bin/env python3
"""Run the quick checks CI runs, before a push. Takes seconds and builds nothing.

Exit 0 when every check passed or did not apply, 1 when one failed or could not run.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DEBUG = ".build/out/Intermediates.noindex/KeyPath.build/Debug"
PRODUCTS = ".build/out/Products/Debug"
BUILD = "Run a Debug build first: build-slot swift build"
CATALOG = "Sources/KeyPathRulesCore/Resources/rule-collection-catalog.json"
RULE_TEST = "Tests/KeyPathTests/Integration/PerRuleOptionCoverageTests.swift"
BUILD_TESTS = ("Build the tests first: KEYPATH_TEST_FILTER=PerRuleOptionCoverageTests "
               "build-slot -- ./Scripts/run-tests-safe.sh")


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
    return [name for module in modules
            for name in uncompiled(root, f"{module}-t", (root / "Sources" / module).rglob("*.swift"))]


def uncompiled(root, target, sources):
    """The files of these that the target's last Debug build did not compile in their current form."""
    # The compiler leaves .stringsdata alone when an edit changed no text, but
    # rewrites the .d file beside it each time it compiles the source.
    built = {path.stem: max(file.stat().st_mtime for file in (path, path.with_suffix(".d")) if file.exists())
             for path in (root / DEBUG / f"{target}.build").rglob("*.stringsdata")}
    return [str(path.relative_to(root)) for path in sorted(sources)
            if path.stat().st_mtime > built.get(path.stem, 0)]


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


def rule_and_lint_tests(root, run=run):
    """Run two sets of fast tests from the last test build, once sure that it is current.

    The lint tests read the source files as they are now. PerRuleOptionCoverageTests uses the
    compiled KeyPathRulesCore and KeyPathCore. So nothing else needs to be up to date.
    """
    if changed_files(root, ["Sources", "Tests", CATALOG], (".swift", CATALOG), run) == []:
        return True, "skipped: no Swift or rule catalog changes against origin/master"
    bundle = root / PRODUCTS / "KeyPathTests.xctest"
    binary = bundle / "Contents/MacOS/KeyPathTests"
    if not binary.exists():
        return False, f"no test build in this checkout. {BUILD_TESTS}"

    tests = [root / RULE_TEST, *sorted((root / "Tests/KeyPathTests/Lint").glob("*.swift"))]
    stale = uncompiled(root, "KeyPathTests-p", tests) + stale_sources(root, ["KeyPathRulesCore", "KeyPathCore"])
    # A plain `swift build` compiles the sources and leaves the tests linked to the old ones.
    objects = [*(root / DEBUG / "KeyPathRulesCore-t.build").rglob("*.o"),
               *(root / DEBUG / "KeyPathCore-t.build").rglob("*.o"),
               *(path for path in (root / DEBUG / "KeyPathTests-p.build").rglob("*.o")
                 if path.stem in {test.stem for test in tests})]
    if any(path.stat().st_mtime > binary.stat().st_mtime for path in objects):
        stale.append("the last build of the app")
    copy = root / PRODUCTS / "KeyPath_KeyPathRulesCore.bundle/Contents/Resources" / Path(CATALOG).name
    if not copy.exists() or copy.read_bytes() != (root / CATALOG).read_bytes():
        stale.append(CATALOG)
    if stale:
        more = f" and {len(stale) - 5} more" if len(stale) > 5 else ""
        return False, f"the test build is older than {', '.join(stale[:5])}{more}. {BUILD_TESTS}"

    classes = [name for test in tests for name in re.findall(r"^(?:final )?class (\w+): \w*TestCase\b", test.read_text(), re.M)]
    with tempfile.TemporaryDirectory() as home:
        passed, output = run(root, "env", f"HOME={home}", "SWIFT_TEST=1", "SKIP_EVENT_TAP_TESTS=1", "KEYPATH_LOG_LEVEL=3",
                             "xcrun", "xctest", "-XCTest", ",".join(f"KeyPathTests.{name}" for name in classes), str(bundle))
    if not passed:
        errors = [line for line in output.splitlines() if "error:" in line]
        return False, "\n".join(errors) or output
    # xctest succeeds when it finds no test by that name.
    missing = [name for name in classes if f"Test Suite '{name}' passed" not in output]
    if missing or not classes:
        return False, f"these tests did not run: {', '.join(missing) or 'all'}. {BUILD_TESTS}"
    return True, output


CHECKS = {
    "Held rules": lambda root: run(root, sys.executable, "Scripts/check-held-rules.py"),
    "Rule and lint tests": rule_and_lint_tests,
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
