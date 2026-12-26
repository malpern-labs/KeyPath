"""Read-only time-to-verification report. A rerun is a new attempt at the same SHA."""
import json
import math
from pathlib import Path


def grades(run):
    """Grade one dispatched lane. These measurements cannot grade the whole fleet."""
    end = run.get("finished", {})
    code = end.get("exit")
    dispatch = run.get("dispatch", {})
    host = dispatch.get("host")
    total = end.get("elapsed")
    scheduling = dispatch.get("elapsed")
    slot = end.get("slotWait")
    if host == "linux" and slot is None:
        slot = 0  # Portable jobs have no macOS build slot.
    share = None
    grade = "N/A"
    if (host and code is not None and all(isinstance(x, (float, int)) and math.isfinite(x)
                                          and x >= 0 for x in (total, scheduling, slot))
            and total > 0 and scheduling + slot <= total):
        share = (scheduling + slot) / total
        grade = "ABCDF"[sum(share > limit for limit in (.05, .15, .30, .50))]
    if code is None:
        issue, reason = "N/A", "missing completion"
    elif code == 75:
        issue, reason = "D", "no eligible host"
    elif code:
        issue, reason = "D", "verification failed"
    elif share is None:
        issue, reason = "B", "missing or inconsistent timing"
    elif any("unavailable" in sample and sample["unavailable"] not in ("low-idle", "high-load", "reserved")
             for sample in run.get("sample", {}).get("readings", {}).values()):
        issue, reason = "B", "host probe failed"
    elif end.get("resamples") or share > .15:
        issue, reason = "B", "admission retried or elevated wait"
    else:
        issue, reason = "A", "no dispatch issue observed"
    return dict(resourceGrade=grade, issueGrade=issue, issue=reason,
                waitPercent=round(100 * share, 2) if share is not None else None)


def report(events):
    groups = {}
    filters = {}
    for event in events:
        if event["stage"] == "requested":
            filters[event["run"]] = event.get("filter", "")
        group = groups.setdefault((event["sha"], event["job"], filters.get(event["run"], "")), {})
        run = group.setdefault(event["run"], {})
        run[event["stage"]] = event
    for (sha, job, pattern), group in groups.items():
        runs = [r for r in group.values() if "requested" in r]
        if not runs:
            continue
        start = min(r["requested"]["at"] for r in runs)
        ends = [r["finished"] for r in runs if "finished" in r]
        successes = [e["at"] for e in ends if e["exit"] == 0]
        implemented = runs[0]["requested"].get("implemented")
        yield dict(sha=sha, job=job, pattern=pattern,
                   commitToVerifiedSeconds=round(min(successes)-implemented, 2)
                   if implemented and successes and implemented <= min(successes) else None, attempts=len(runs), retries=len(runs)-1,
                   incomplete=len(runs)-len(ends), failures=sum(e["exit"] != 0 for e in ends),
                   firstVerifiedSeconds=round(min(successes)-start, 2) if successes else None,
                   timings=[dict(**grades(r), run=r["requested"]["run"], host=r.get("dispatch", {}).get("host"),
                                 scheduling=r.get("dispatch", {}).get("elapsed"),
                                 slot=r.get("finished", {}).get("slotWait"),
                                 total=r.get("finished", {}).get("elapsed"),
                                 exit=r.get("finished", {}).get("exit")) for r in runs])


if __name__ == "__main__":
    path = Path.home() / ".local/state/keypath-fleet/runs.jsonl"
    with path.open() as stream:
        for row in report(json.loads(line) for line in stream):
            print(json.dumps(row))
