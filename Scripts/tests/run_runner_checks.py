"""Run the runner checks in isolated processes. Pass the logged seed to replay the order."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import random
import secrets
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
# Every test file here. A list kept by hand had left out nine of them (January 2, 2027).
MODULES = sorted("Scripts.tests." + path.stem for path in Path(__file__).parent.glob("test_*.py"))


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
            cwd=ROOT, timeout=45,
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
