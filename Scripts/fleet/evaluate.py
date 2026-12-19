"""Read-only time-to-verification report. A rerun is a new attempt at the same SHA."""
import json
from pathlib import Path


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
                   timings=[dict(host=r.get("dispatch", {}).get("host"),
                                 scheduling=r.get("dispatch", {}).get("elapsed"),
                                 slot=r.get("finished", {}).get("slotWait"),
                                 total=r.get("finished", {}).get("elapsed"),
                                 exit=r.get("finished", {}).get("exit")) for r in runs])


if __name__ == "__main__":
    path = Path.home() / ".local/state/keypath-fleet/runs.jsonl"
    with path.open() as stream:
        for row in report(json.loads(line) for line in stream):
            print(json.dumps(row))
