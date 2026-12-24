"""Run trusted, pushed KeyPath revisions from either Mac. Never deploy or send input."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shlex
import subprocess as sp
import sys
import time
import uuid

if __package__:
    from . import worker
    from .evaluate import grades
else:
    import worker
    from evaluate import grades

WORKER = Path(__file__).with_name("worker.py")
HOSTS = {"air": "air", "mini": "malpern@mini", "linux": "linux"}


def controller(name=None):
    """Which Mac this is. Never guess: the wrong answer would skip SSH to the other Mac."""
    if name is None:
        name = sp.check_output(["/usr/sbin/scutil", "--get", "LocalHostName"], text=True, timeout=5)
    name = name.strip().lower()
    if name not in ("air", "mini"):
        raise ValueError(f"run this from the Air or the Mini, not {name!r}")
    return name


def command(host, local, *args):
    if host == local:
        return [sys.executable, "-B", str(WORKER), *args]
    return ["ssh", "-T", "-oBatchMode=yes", "-oConnectTimeout=5", "-oServerAliveInterval=15",
            "-oServerAliveCountMax=3", HOSTS[host], shlex.join(["/usr/bin/python3", "-B", "-", *args])]


def probe(host, local):
    try:
        result = sp.check_output(command(host, local, "status"), input=WORKER.read_bytes(), timeout=24,
                                 stderr=sp.DEVNULL)
        return json.loads(result)
    except (OSError, sp.SubprocessError, ValueError) as exc:
        return {"unavailable": type(exc).__name__}


def power_hold(name, data):
    """Why the Air must not take automatic work, or None. The Mini has no battery."""
    if name != "air" or "unavailable" in data or data.get("power") == "ac":
        return None
    return "on battery" if data.get("power") == "battery" else "power state unknown"


def choose(job, hosts, allow_battery=False):
    scores = {}
    for name, data in hosts.items():
        if (job == "portable") != (name == "linux") or "unavailable" in data:
            continue
        if power_hold(name, data) and not allow_battery:
            continue
        if data["pressure"] != 1 or data["memoryFree"] < 20:
            continue
        if name == "linux":
            if data["load"] < 1.5:
                return name
            continue
        if data["busy"] >= data["slots"] or data["queuedEstimate"] or data["idle"] < worker.MIN_IDLE:
            continue
        penalty = 0 if name == ("air" if job == "focused" else "mini") else 0.45
        scores[name] = (penalty + data["busy"] / data["slots"]
                        - data["memoryFree"] / 100 - data["idle"] / 100)
    return min(scores, key=scores.get) if scores else None


def append(path, **fields):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with os.fdopen(os.open(path, os.O_CREAT | os.O_APPEND | os.O_WRONLY, 0o600), "a") as f:
        f.write(json.dumps(dict(fields, at=time.time())) + "\n")


def combined(codes):
    return next((code for code in codes if code not in (0, 75)), max(codes))


def dispatch(job, args, sha, ref, ledger, batch, observe=None, launch=sp.Popen):
    observe = observe or (lambda name: probe(name, args.controller))
    started = time.monotonic()
    run = uuid.uuid4().hex
    host, rc, waits, slot, noted = None, 75, 0, None, None

    stages = {}

    def event(stage, **extra):
        stages[stage] = dict(batch=batch, job=job, sha=sha, run=run, host=host,
                             elapsed=round(time.monotonic()-started, 3), stage=stage, **extra)
        append(ledger, **stages[stage])

    event("requested", implemented=args.implemented, filter=args.filter, controller=args.controller)
    try:
        names = ["linux"] if job == "portable" else ["mini", "air"]
        while True:
            with ThreadPoolExecutor() as pool:
                readings = dict(zip(names, pool.map(observe, names)))
            host = choose(job, readings, args.allow_battery)
            held = {name: why for name in names if (why := power_hold(name, readings[name]))}
            event("sample", readings=readings, held=held, allowBattery=args.allow_battery)
            if held and held != noted:
                noted = held
                print(job, *(f"{name}: {why}, {'used anyway' if args.allow_battery else 'skipped'}"
                             for name, why in held.items()), file=sys.stderr)
            if host:
                break
            left = args.wait - (time.monotonic() - started)
            if left <= 0:
                print(job, "no eligible host", readings, file=sys.stderr)
                return rc
            waits += 1
            time.sleep(min(10, left))
        event("dispatch")
        print(job, host, sha, flush=True)
        rc = 1
        with WORKER.open() as source, launch(command(host, args.controller, job, sha, ref, args.filter),
                                               stdin=source, stdout=sp.PIPE, text=True,
                                               errors="replace") as child:
            for line in child.stdout:
                if line.startswith("slot_wait_seconds="):
                    slot = float(line.split("=")[1])
                print(line, end="", flush=True)
            rc = child.wait()
            if rc == 75:
                rc = 1  # Only the scheduler may signal admission failure.
            if rc < 0:
                rc = 128 - rc
        return rc
    finally:
        event("finished", exit=rc, resamples=waits, slotWait=slot)
        print(json.dumps(dict(job=job, run=run, host=host, exit=rc, **grades(stages))),
              file=sys.stderr, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("job", choices=["status", "portable", "focused", "full", "verify"])
    parser.add_argument("--filter", default="")
    parser.add_argument("--wait", type=int, default=60)
    parser.add_argument("--allow-battery", action="store_true",
                        help="let the Air take work on battery or when its power state is unknown")
    args = parser.parse_args()
    try:
        args.controller = controller()
    except (OSError, sp.SubprocessError, ValueError) as error:
        parser.error(f"cannot tell which Mac this is: {error}")
    if args.job == "status":
        with ThreadPoolExecutor() as pool:
            print(json.dumps(dict(zip(HOSTS, pool.map(lambda host: probe(host, args.controller), HOSTS))), indent=2))
        return 0
    if bool(args.filter) != (args.job == "focused"):
        parser.error("supply --filter only for focused checks")
    def git(*args):
        return sp.check_output(["git", *args], text=True).strip()
    sha = git("rev-parse", "HEAD")
    ref = git("branch", "--show-current")
    if not ref or git("status", "--porcelain") or git("rev-parse", "refs/remotes/origin/" + ref) != sha:
        parser.error("commit and push the clean source branch first")
    args.implemented = int(git("show", "-s", "--format=%ct", "HEAD"))
    ledger = Path.home() / ".local/state/keypath-fleet/runs.jsonl"
    jobs = ["portable", "full"] if args.job == "verify" else [args.job]
    batch = uuid.uuid4().hex
    with ThreadPoolExecutor() as pool:
        results = [pool.submit(dispatch, job, args, sha, ref, ledger, batch) for job in jobs]
        return combined([f.result() for f in results])


if __name__ == "__main__":
    sys.exit(main())
