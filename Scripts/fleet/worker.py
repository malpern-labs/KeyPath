"""Fixed jobs only. Sent over SSH on stdin to the selected trusted host."""
import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import time
import uuid

# Percent of a Mac's CPU that must be idle to take a job. Load average cannot say this: two
# simulators start hundreds of short-lived processes, so the Mini read 250 while half idle.
MIN_IDLE = 25


def output(*cmd):
    return sp.check_output(cmd, text=True, timeout=15).strip()


def occupancy(status, processes):
    slots = int(status.split()[1])
    rows = [line for line in status.splitlines() if re.match(r"^  slot [0-9]+: ", line)]
    if len(rows) != slots or slots <= 0:
        raise ValueError("unexpected build-slot output")
    busy = sum(not re.fullmatch(r"  slot [0-9]+: free", row) for row in rows)
    wrappers = sum(bool(re.match(r"^(?:\S*(?:[Pp]ython[\d.]*|bash|zsh) +)?(?:\S*/)?build-slot (?!status|report)", line))
                   for line in processes.splitlines())
    return slots, busy, max(0, wrappers - busy)


def passed(line):
    return bool(re.match(r"✅ (Swift test succeeded|All tests passed) \([1-9]", line))


def power():
    """"ac", "battery", or None when macOS gives no clear answer."""
    try:
        source = re.search(r"drawing from '([^']+)'", output("pmset", "-g", "batt"))
    except (OSError, sp.SubprocessError):
        return None
    return {"AC Power": "ac", "Battery Power": "battery"}.get(source[1]) if source else None


def pressure():
    cores = os.cpu_count() or 1
    load = round(os.getloadavg()[0] / cores, 2)
    if sys.platform == "darwin":
        idle = float(re.search(r"([\d.]+)% idle", output("top", "-l", "1", "-n", "0"))[1])
        # Already ineligible. Avoid a slow process census on a saturated Mac.
        if idle < MIN_IDLE:
            return dict(unavailable="low-idle", idle=idle, load=load)
        status = output("build-slot", "status")
        level = int(output("sysctl", "-n", "kern.memorystatus_vm_pressure_level"))
        free = int(re.search(r"free percentage: (\d+)%", output("memory_pressure", "-Q"))[1])
        # Wrapper processes include holders. Count only wrappers, never their children.
        processes = output("ps", "-U", str(os.getuid()),
                           "-o", "command=")
        slots, busy, queued = occupancy(status, processes)
        source = power()
    else:
        mem = dict(re.findall(r"^(MemTotal|MemAvailable):\s+(\d+)", Path("/proc/meminfo").read_text(), re.M))
        free = 100 * int(mem["MemAvailable"]) // int(mem["MemTotal"])
        level, idle, slots, busy, queued = 1, None, None, None, None
        source = None
    return dict(load=load, idle=idle, memoryFree=free, pressure=level,
                slots=slots, busy=busy, queuedEstimate=queued, power=source)


def run(job, sha, ref, pattern):
    if job not in ("portable", "full", "focused") or not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("invalid job or revision")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._/-]*", ref):
        raise ValueError("expected a pushed branch")
    root = Path.home() / "local-code"
    repo = root / ("keypath-validation" if job == "portable" else "keypath")
    work = root / "keypath-worktrees" / ("fleet-" + uuid.uuid4().hex)

    def git(*args):
        sp.run(["git", "-C", repo, *args], check=True, timeout=180)

    if output("git", "-C", repo, "ls-remote", "--exit-code", "origin", "refs/heads/" + ref).split()[0] != sha:
        raise ValueError("pushed branch changed")
    git("fetch", "--no-write-fetch-head", "--no-recurse-submodules", "origin", "refs/heads/" + ref)
    git("worktree", "add", "--detach", work, sha)
    try:
        sp.run(["git", "submodule", "update", "--init", "--reference", repo / "External/kanata",
                "External/kanata"], cwd=work, timeout=200, check=True)
        if output("git", "-C", work, "rev-parse", "HEAD") != sha:
            raise ValueError("revision mismatch")
        if job == "portable":
            return sp.call([sys.executable, "-B", "Scripts/fleet/portable.py"], cwd=work)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("KEYPATH_", "TEST_", "SWIFT_", "SNAPSHOT", "SCRATCH_PATH"))}
        env.update(TIMEOUT_SECONDS="1200", SWIFT_TEST_ARGS="--parallel --num-workers 4",
                   KEYPATH_SWIFT_BUILD_JOBS="4")
        if job == "focused":
            if not pattern:
                raise ValueError("missing filter")
            env["KEYPATH_TEST_FILTER"] = pattern
        # Measure actual slot acquisition independently of total test duration.
        start = time.clock_gettime(time.CLOCK_MONOTONIC)
        script = "./Scripts/test-full.sh" if job == "full" else "./Scripts/run-tests-safe.sh"
        marker = ('import sys,time,os; print("slot_wait_seconds=%.3f" % '
                  '(time.clock_gettime(time.CLOCK_MONOTONIC)-float(sys.argv[1])),flush=True); os.execl(sys.argv[2],sys.argv[2])')
        with sp.Popen(["build-slot", "--", sys.executable, "-c", marker, str(start), script],
                      cwd=work, env=env, stdout=sp.PIPE, text=True, errors="replace") as child:
            evidence = False
            for line in child.stdout:
                print(line, end="", flush=True)
                evidence |= passed(line)
            return child.wait() or (0 if evidence else 1)
    finally:
        # Only our UUID path. Refuse to discard any untracked or edited source.
        if not output("git", "-C", work, "status", "--porcelain"):
            git("worktree", "remove", "--force", work)
        else:
            print("Retained changed worktree", work, file=sys.stderr)


if __name__ == "__main__":
    os.environ["PATH"] = os.path.expanduser("~/.local/bin:") + str(Path.home() / ".cargo/bin") + ":/opt/homebrew/bin:" + os.environ["PATH"]
    if sys.argv[1] == "status":
        print(json.dumps(pressure()))
    else:
        sys.exit(run(*sys.argv[1:]))
