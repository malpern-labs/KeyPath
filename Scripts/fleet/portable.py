"""Run from a trusted KeyPath worktree. This is an offline simulator, not hardware acceptance."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

MODS = "lmet rmet lctl rctl lalt ralt lsft rsft".split()
KEYPAD = """(defsrc a b c)
(deflayer base (layer-while-held nav) b c)
(deflayer nav _ kprt NumpadEqual)
"""


def profile(shift):
    blocked = MODS[1:6] if shift else MODS[1:]
    conditions = " ".join(f"(input real {key})" for key in blocked)
    keys = " ".join(MODS)
    return f"""(defsrc {keys} a b q)
(deflayer base {keys}
  (switch
    ({conditions}) a break
    ((input real lmet)) (unmod (lmet) b) break
    () a break)
  b a)
"""


def cases(shift):
    yield "+lsft +lmet +a -lsft -a -lmet", (
        "+lsft +lmet -lmet +b -lsft -b +lmet -lmet" if shift
        else "+lsft +lmet +a -lsft -a -lmet")
    yield "+a +lmet -a +a -a -lmet", "+a +lmet -a -lmet +b -b +lmet -lmet"
    yield "+lmet +a -lmet -a +q -q", "+lmet -lmet +b -b +a -a"
    yield "+lmet +a -a +a -a +q -q -lmet", "+lmet -lmet +b -b +lmet -lmet +b -b +lmet +a -a -lmet"
    yield "+lmet +q -q -lmet", "+lmet +a -a -lmet"
    for mask in range(256):
        held = [key for i, key in enumerate(MODS) if mask & (1 << i)]
        down = ["+" + key for key in held]
        up = ["-" + key for key in reversed(held)]
        match = mask in ({1, 65, 129, 193} if shift else {1})
        out = ["-lmet", "+b", "-b", "+lmet"] if match else ["+a", "-a"]
        yield " ".join(down + ["+a", "-a"] + up), " ".join(down + out + up)


def outputs(data):
    held = set()
    result = []
    for event in data["events"]:
        if event["type"] != "output":
            continue
        key = event["key"]
        if event["action"] == "press" and key not in held:
            held.add(key)
            result.append("+" + key)
        elif event["action"] == "release" and key in held:
            held.remove(key)
            result.append("-" + key)
        else:
            raise ValueError(f"unexpected event {event}")
    if held or data["finalLayer"] != "base":
        raise ValueError(f"unreleased keys {held} or layer {data['finalLayer']}")
    return " ".join(result)


def sweep(binary, root):
    digest = hashlib.sha256()
    overlap = {}
    count = 0

    def run(sequence, expected=None):
        nonlocal count
        report = " t:20 ".join(("d:" if key.startswith("+") else "u:") + key[1:]
                               for key in sequence.split())
        (root / "sim.txt").write_text(report + " t:20\n")
        proc = subprocess.run(
            [binary, "--cfg", "profile.kbd", "--sim", "sim.txt", "--json"],
            cwd=root, env={"HOME": str(root), "TMPDIR": str(root)}, timeout=10, capture_output=True)
        if proc.returncode:
            sys.stderr.buffer.write(proc.stderr)
            proc.check_returncode()
        data = json.loads(proc.stdout)
        actual = outputs(data)
        if expected is not None and actual != expected:
            raise ValueError(f"{sequence}: wanted {expected}, got {actual}")
        digest.update(json.dumps(data, sort_keys=True).encode())
        count += 1
        return data

    cfg = root / "profile.kbd"
    cfg.write_text(KEYPAD)
    keypad = run("+a +b -b +c -c -a", "+kprt -kprt +NumpadEqual -NumpadEqual")
    layers = [e["to"] for e in keypad["events"] if e["type"] == "layer"]
    if layers != ["nav", "base"] or keypad["duration_ms"] != 120:
        raise ValueError("keypad layer or timing regression")
    for shift in (False, True):
        cfg.write_text(profile(shift))
        for sequence, expected in cases(shift):
            run(sequence, expected)
        # Known stock-switch limitation. Never count this diagnostic as a passing mapping.
        overlap["shift" if shift else "exact"] = outputs(run("+lmet +a +q -q -a -lmet"))
    return dict(simulations=count, overlapDiagnostics=overlap, timelineSHA256=digest.hexdigest())


def build():
    source = Path("External/kanata")
    pin = subprocess.check_output(["git", "rev-parse", "HEAD:External/kanata"], text=True).strip()
    actual = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=source, text=True).strip()
    dirty = subprocess.check_output(["git", "status", "--porcelain"], cwd=source)
    if actual != pin or dirty:
        raise ValueError("expected clean initialized Kanata at " + pin)
    cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")).resolve()
    target = cache / "keypath" / "simulator" / pin
    slot = ["build-slot", "--"] if shutil.which("build-slot") else []
    # Let Cargo validate toolchain and dependency fingerprints and lock its target.
    subprocess.run(slot + ["cargo", "build", "--release", "--locked", "-p", "kanata-sim",
                           "--target-dir", target], cwd=source, check=True, stdout=sys.stderr, timeout=900)
    return pin, target / "release/kanata_simulated_input"


def main():
    summary = {}
    start = time.monotonic()
    phase = "portable"
    try:
        for command in [
            [sys.executable, "-B", "-m", "unittest", "Scripts.tests.test_generate_keyboard_detection_index",
             "Scripts.tests.test_check_app_intents_metadata", "Scripts.tests.test_test_deadline",
             "Scripts.fleet.test_portable", "Scripts.fleet.test_lab", "Scripts.fleet.test_fleet"],
            [sys.executable, "-B", "Scripts/lab/tests/scenario-result-tests.py"],
            [sys.executable, "-B", "Scripts/lab/tests/scenario-report-tests.py"],
            ["bash", "Scripts/lint-no-sleep.sh"],
        ]:
            subprocess.run(command, check=True, stdout=sys.stderr, timeout=120)
        scripts = [p for p in Path("Scripts").rglob("*.sh") if b"bash" in p.read_bytes().split(b"\n", 1)[0]]
        for script in scripts:
            subprocess.run(["bash", "-n", script], check=True, timeout=10)
        summary.update(shellFiles=len(scripts), portableSeconds=round(time.monotonic() - start, 3))
        phase = "build"
        then = time.monotonic()
        pin, binary = build()
        summary.update(kanata=pin, buildSeconds=round(time.monotonic() - then, 3))
        phase = "simulation"
        then = time.monotonic()
        with tempfile.TemporaryDirectory() as tmp:
            summary.update(sweep(binary, Path(tmp)))
        summary.update(simulationSeconds=round(time.monotonic() - then, 3))
        phase = "passed"
    finally:
        print(json.dumps(dict(summary, phase=phase, elapsed=round(time.monotonic() - start, 3))))


if __name__ == "__main__":
    main()
