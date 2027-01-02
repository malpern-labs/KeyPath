"""Run the runner checks in isolated processes. Pass the logged seed to replay the order."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import random
import secrets
import subprocess
import sys
import unittest

MODULES = ("test_runner_arguments", "test_runner_summary", "test_test_deadline", "test_test_bridge", "test_bridge_cache", "test_quick_deploy", "test_poltergeist_build_slot", "test_qa_installed_app", "test_verify_keypath_relaunch", "test_publish_guides", "test_check_held_rules", "test_pre_push_check", "test_stringsdata_leftovers", "test_verify_public_release", "test_release_picture_tests", "test_render_pictures", "test_worktree_for_branch")


def case_ids(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            yield from case_ids(test)
        else:
            yield test.id()


def run_case(name):
    try:
        result = subprocess.run(
            [sys.executable, "-B", "-m", "unittest", "-v", name],
            cwd=Path(__file__).resolve().parent, timeout=45,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
    except subprocess.TimeoutExpired as error:
        return False, f"{name} timed out after {error.timeout}s\n"
    return result.returncode == 0, result.stdout


if __name__ == "__main__":
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else secrets.randbits(32)
    print(f"Replay with python3 -B Scripts/tests/run_runner_checks.py {seed}", flush=True)
    loader = unittest.TestLoader()
    names = list(case_ids(loader.loadTestsFromNames(MODULES)))
    if loader.errors:
        sys.exit("\n".join(loader.errors))
    if not names:
        sys.exit("No runner checks found")
    random.Random(seed).shuffle(names)
    failed = 0
    with ThreadPoolExecutor(max_workers=3) as pool:
        for passed, output in pool.map(run_case, names):
            print(output, end="")
            failed += not passed
    print(f"{len(names)} runner checks, {failed} failed")
    sys.exit(bool(failed))
