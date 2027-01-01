#!/usr/bin/env python3
"""Validate a RIFT events.jsonl and read the heals back from it.

The lifecycle scripts write one JSON object per line (docs/events.md). This
tool checks that contract from the file and recomputes what a heal did, so a
heal duration in a report is read from the events rather than derived:

  - every line is a JSON object with an integer `ts` and a known `event`;
  - every event carries exactly the fields docs/events.md lists, with the
    listed type (int, num or str);
  - no value looks like a credential (a URL with a password, a token);
  - a file with no line is refused; a run in the log begins with run.begin,
    ends with one run.summary, and that summary's attempted, healed and failed
    agree with the call events beside it
  - each heal that begins ends exactly once, `probes` on the ending event
    equals the number of heal probes between its bounds, `heal.verified` is
    written only when the last of those probes answered, and `seconds` agrees
    with the timestamps; `exits` equals the bounces, a probe on a walled exit
    is followed by a new rotation before any further probe, and every given-up
    exit has its heal.exhausted event (below the budget, after a wall probe)
    with the timestamps to within half a second;
  - a `run.summary` adds up (ok + healed + failed == attempted).

Usage
  events_evidence.py <events.jsonl> [--json]
Exit 0 = the file is complete and consistent, 1 = at least one problem, 2 = the
file cannot be read.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

# event -> {field: type}. Every event also has ts (int) and event (str).
SCHEMA: dict[str, dict[str, str]] = {
    "start.begin": {"passes": "int"},
    "app.launch": {"display": "str"},
    "service.alive": {"url": "str", "waited_s": "int"},
    "egress.routing": {"waited_s": "int", "transport": "str", "exit_ip": "str"},
    "gateway.ready": {"port": "int", "waited_s": "int"},
    "gateway.timeout": {"port": "int", "waited_s": "int", "last_code": "str"},
    "probe": {"phase": "str", "verdict": "str", "rc": "int", "seconds": "num"},
    "start.ready": {"pass": "int", "seconds": "num", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "start.failed": {"passes": "int", "seconds": "num", "transport": "str", "exit_ip": "str"},
    "rotation.observed": {"from": "int", "to": "int", "waited_s": "int", "transport": "str", "exit_ip": "str"},
    "rotation.timeout": {"waited_s": "int", "transport": "str", "exit_ip": "str"},
    "bounce.begin": {},
    "bounce.done": {"seconds": "num"},
    "heal.begin": {"rotations": "int", "transport": "str", "exit_ip": "str"},
    "heal.verified": {"probes": "int", "seconds": "num", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "heal.failed": {"probes": "int", "verdict": "int", "seconds": "num", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "heal.exhausted": {"exits": "int", "max_exits": "int", "probes": "int", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "run.begin": {"calls": "int", "model": "str", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "call": {"seq": "int", "attempt": "int", "verdict": "str", "rc": "int", "seconds": "num", "rotations": "int"},
    "call.retry": {"seq": "int", "reason": "str", "settle_s": "int"},
    "call.failed": {"seq": "int", "verdict": "int", "consecutive_fails": "int"},
    "wall.hit": {"seq": "int", "rotations": "int", "transport": "str", "exit_ip": "str"},
    "run.stopped": {"reason": "str", "at_call": "int"},
    "run.summary": {"ok": "int", "healed": "int", "failed": "int", "attempted": "int", "calls": "int",
                    "rotations_start": "int", "rotations_end": "int", "elapsed_s": "int", "stopped": "str"},
    "doctor.begin": {"repair": "int", "probe": "int"},
    "doctor.check": {"check": "str", "status": "str", "detail": "str", "repair": "int"},
    "doctor.repair": {"what": "str", "from": "str"},
    "doctor.rechecked": {"checks": "str"},
    "doctor.summary": {"failed": "int", "checks": "int"},
}
# Optional fields: present only on some occurrences.
OPTIONAL: dict[str, dict[str, str]] = {
    "probe": {"out_bytes": "int", "try": "int"},
    "heal.verified": {"exits": "int"}, "heal.failed": {"exits": "int", "burned_exits": "int", "reason": "str"},
    "start.failed": {"rotations": "int", "reason": "str"},
}
CREDENTIAL_RE = re.compile(r"://[^\s/@:]+:[^\s/@]+@|ghp_[A-Za-z0-9]{20,}|github_pat_|-----BEGIN")
HEAL_ENDS = ("heal.verified", "heal.failed")


def _type_ok(value, kind: str) -> bool:
    if kind == "int":
        return isinstance(value, int) and not isinstance(value, bool)
    if kind == "num":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    return isinstance(value, str)


def check_event(line_no: int, obj: object) -> list[str]:
    if not isinstance(obj, dict):
        return [f"line {line_no}: not a JSON object"]
    problems = []
    ts, name = obj.get("ts"), obj.get("event")
    if not isinstance(ts, int) or isinstance(ts, bool):
        problems.append(f"line {line_no}: ts is not an integer")
    if not isinstance(name, str) or name not in SCHEMA:
        return problems + [f"line {line_no}: unknown event {name!r}"]
    required, optional = SCHEMA[name], OPTIONAL.get(name, {})
    allowed = set(required) | set(optional) | {"ts", "event"}
    for key, kind in required.items():
        if key not in obj:
            problems.append(f"line {line_no}: {name} lacks {key}")
        elif not _type_ok(obj[key], kind):
            problems.append(f"line {line_no}: {name}.{key} is not {kind}: {obj[key]!r}")
    for key, kind in optional.items():
        if key in obj and not _type_ok(obj[key], kind):
            problems.append(f"line {line_no}: {name}.{key} is not {kind}: {obj[key]!r}")
    extra = set(obj) - allowed
    if extra:
        problems.append(f"line {line_no}: {name} has fields not in docs/events.md: {sorted(extra)}")
    for key, value in obj.items():
        if isinstance(value, str) and CREDENTIAL_RE.search(value):
            problems.append(f"line {line_no}: {name}.{key} looks like a credential")
    return problems


def load(path: Path) -> tuple[list[dict], list[str]]:
    events: list[dict] = []
    problems: list[str] = []
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        return [], [f"cannot read {path}: {error}"]
    for line_no, line in enumerate(text.splitlines(), start=1):
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError as error:
            problems.append(f"line {line_no}: not JSON ({error.msg})")
            continue
        problems.extend(check_event(line_no, obj))
        events.append(obj if isinstance(obj, dict) else {})
    return events, problems


def heals(events: list[dict]) -> tuple[list[dict], list[str]]:
    """Walk the events and recompute each heal: its probes, its exits, its end, its seconds."""
    found: list[dict] = []
    problems: list[str] = []
    open_begin: dict | None = None
    probes: list[dict] = []
    bounces = 0          # bounce.begin events since the heal began
    rotated_since_wall = True   # a rotation was observed since the last wall probe
    exhausted: list[dict] = []
    for ev in events:
        name = ev.get("event")
        if name == "heal.begin":
            if open_begin is not None:
                problems.append("a heal.begin follows an unfinished heal.begin")
            open_begin, probes = ev, []
            bounces, rotated_since_wall, exhausted = 0, True, []
        elif open_begin is not None and name == "bounce.begin":
            bounces += 1
        elif open_begin is not None and name == "rotation.observed":
            rotated_since_wall = True
        elif name == "probe" and ev.get("phase") == "heal" and open_begin is not None:
            if probes and probes[-1].get("verdict") == "wall" and not rotated_since_wall:
                problems.append("a heal probe on a walled exit is followed by another probe without a new rotation")
            rotated_since_wall = False
            probes.append(ev)
        elif open_begin is not None and name == "heal.exhausted":
            exhausted.append(ev)
            if not (isinstance(ev.get("exits"), int) and isinstance(ev.get("max_exits"), int) and ev["exits"] < ev["max_exits"]):
                problems.append(f"heal.exhausted with exits={ev.get('exits')} max_exits={ev.get('max_exits')}: not below the budget")
            if ev.get("exits") != bounces:
                problems.append(f"heal.exhausted says exits={ev.get('exits')} after {bounces} bounce(s)")
            if not probes or probes[-1].get("verdict") != "wall":
                problems.append("heal.exhausted without a last heal probe on the wall")
        elif name in HEAL_ENDS:
            if open_begin is None:
                problems.append(f"{name} without a heal.begin")
                continue
            begin_ts, end_ts = open_begin.get("ts", 0), ev.get("ts", 0)
            expected_seconds = round((end_ts - begin_ts) / 1000, 1)
            verdicts = [p.get("verdict") for p in probes]
            record = {
                "begin_ts": begin_ts, "end": name, "seconds": ev.get("seconds"),
                "probes": ev.get("probes"), "probe_verdicts": verdicts,
                "exits": ev.get("exits", bounces), "bounces": bounces,
                "exit_ip": ev.get("exit_ip"), "transport": ev.get("transport"),
            }
            found.append(record)
            if "exits" in ev and ev["exits"] != bounces:
                problems.append(f"{name} says exits={ev['exits']} but {bounces} bounce(s) were logged")
            if len(exhausted) != max(bounces - 1, 0):
                problems.append(f"{name} with {bounces} bounce(s) but {len(exhausted)} heal.exhausted event(s) for {max(bounces - 1, 0)} given-up exit(s)")
            if ev.get("probes") != len(probes):
                problems.append(f"{name} says probes={ev.get('probes')} but {len(probes)} heal probe(s) were logged")
            if name == "heal.verified" and (not probes or verdicts[-1] != "ok"):
                problems.append("heal.verified without a last heal probe that answered")
            if name == "heal.failed" and verdicts and verdicts[-1] == "ok" and ev.get("verdict") in (None, 0, 3):
                problems.append("heal.failed although the last heal probe answered")
            if ev.get("seconds") is None or abs(float(ev["seconds"]) - expected_seconds) > 0.5:
                problems.append(f"{name}.seconds is {ev.get('seconds')} but the timestamps give {expected_seconds}")
            open_begin, probes = None, []
    if open_begin is not None:
        problems.append("a heal.begin is never ended")
    return found, problems


def summaries(events: list[dict]) -> list[str]:
    """A smoke run in the log must be whole: it begins, it ends once, and its
    summary agrees with the call events beside it (review round 1, F6)."""
    problems = []
    run_events = [ev for ev in events if str(ev.get("event", "")).startswith("run.")]
    if not run_events:
        return problems
    if run_events[0].get("event") != "run.begin":
        problems.append("a run's first event is not run.begin")
    begins = sum(1 for ev in run_events if ev.get("event") == "run.begin")
    ends = [ev for ev in run_events if ev.get("event") == "run.summary"]
    if begins != 1:
        problems.append(f"{begins} run.begin events in one log")
    if len(ends) != 1 or run_events[-1].get("event") != "run.summary":
        problems.append(f"{len(ends)} run.summary events, and the run's last event is {run_events[-1].get('event')}")
    if len(ends) != 1:
        return problems
    summary = ends[0]
    total = summary.get("ok", 0) + summary.get("healed", 0) + summary.get("failed", 0)
    if total != summary.get("attempted"):
        problems.append(f"run.summary adds up to {total} but attempted {summary.get('attempted')}")
    calls = [ev for ev in events if ev.get("event") == "call"]
    attempted = {ev.get("seq") for ev in calls if ev.get("attempt") == 1}
    if len(attempted) != summary.get("attempted"):
        problems.append(f"run.summary says attempted={summary.get('attempted')} but {len(attempted)} call(s) have a first attempt in the log")
    failed = sum(1 for ev in events if ev.get("event") == "call.failed")
    if failed != summary.get("failed"):
        problems.append(f"run.summary says failed={summary.get('failed')} but {failed} call.failed event(s) are logged")
    last_verdict = {}
    for ev in calls:
        last_verdict[ev.get("seq")] = ev.get("verdict")
    healed = sum(1 for ev in events if ev.get("event") == "wall.hit" and last_verdict.get(ev.get("seq")) == "ok")
    if healed != summary.get("healed"):
        problems.append(f"run.summary says healed={summary.get('healed')} but {healed} walled call(s) answered afterwards in the log")
    return problems


def recount(path: Path) -> tuple[list[str], list[dict]]:
    events, problems = load(path)
    found, heal_problems = heals(events)
    return problems + heal_problems + summaries(events), found


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate events.jsonl and read the heals back.")
    parser.add_argument("events", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if not args.events.exists():
        print(f"no events file at {args.events}")
        return 2
    problems, found = recount(args.events)
    events, _ = load(args.events)
    if not events:
        problems.append("no events in the file: a run or a heal writes at least one line")
    if args.json:
        print(json.dumps({"events": str(args.events), "heals": found, "problems": problems}, indent=2))
    else:
        for h in found:
            print(f"heal: {h['end']} in {h['seconds']}s, exits={h['exits']}, probes={h['probes']} {h['probe_verdicts']}, exit {h['exit_ip']} ({h['transport']})")
        for p in problems:
            print(f"  - {p}")
        print(f"EVENTS VERDICT: {'PASS' if not problems else 'FAIL'} ({len(found)} heal(s))")
    return 0 if not problems else 1


if __name__ == "__main__":
    sys.exit(main())
