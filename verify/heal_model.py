#!/usr/bin/env python3
"""The heal as a model, checked on every sequence the budgets allow.

`do_heal` in .github/scripts/start_wazi_app.sh is a loop over exits. Per exit it
waits for a rotation (observed, or not), bounces, and probes the engine up to
WAZI_HEAL_PROBE_TRIES times; a probe answers `ok`, `wall` or `other`. An `ok`
ends the heal with success. Any other verdict ends the exit; the heal moves to
the next exit only when the verdict was `wall` and a rotation was observed, up
to WAZI_HEAL_MAX_EXITS exits.

This file models that loop as a pure function of two inputs, the engine's
answers (a sequence of verdicts) and the app's rotations (a sequence of
yes/no), and runs it on every input the budgets can reach:

  engine answers   every sequence over {ok, wall, other} of length 0..9
                   (3 exits x 3 probes; a shorter sequence ends in `other`,
                   as the scripted engine answers nothing once its list is spent)
  rotations        every pattern of yes/no of length 1..3

On every run it checks:
  verified     exit 0 exactly when the last probe answered ok; on exit 1 the
               reported verdict is the last probe's verdict
  bounded      at most WAZI_HEAL_PROBE_TRIES probes per exit, one bounce per
               exit, at most WAZI_HEAL_MAX_EXITS exits, so the heal always ends
  no re-probe  after a probe answers wall on an exit, no further probe runs on
               that exit
  gave up only when it had to   exit 1 with verdict `other` means the probe
               budget of the last exit was used; exit 1 with verdict `wall`
               means no rotation was observed for that exit, or the exits
               were used up
  exhausted    every exit given up has its exhausted record and only those; an
               exit is given up only after a rotation was observed for it

And it checks that the model is the script's: the scripted scenarios of
verify/test_heal.sh (their verdicts, their rotations and what the real script
did, read from its events by that check) are replayed here with the same
result. The scenarios are the bridge between this model and the shell code;
the properties are proved for the model.

Run:  python3 -I verify/heal_model.py
Exit: 0 when every property holds on every input; 1 otherwise.
"""
from __future__ import annotations

import itertools
import sys

PROBE_TRIES = 3
MAX_EXITS = 3
VERDICTS = ("ok", "wall", "other")


def heal(verdicts: list[str], rotations: list[bool], probe_tries: int = PROBE_TRIES, max_exits: int = MAX_EXITS) -> dict:
    """do_heal on one engine (its answers) and one app (its rotations).

    Returns the outcome and the trace of steps: rotation (observed or not),
    bounce, probe (verdict, exit, try) and exhausted (exit).
    """
    trace: list[tuple] = []
    probes = 0
    exit_try = 1
    vi = ri = 0
    while True:
        rotated = rotations[ri] if ri < len(rotations) else False
        ri += 1
        trace.append(("rotation", rotated))
        trace.append(("bounce", exit_try))
        try_no = 1
        while True:
            verdict = verdicts[vi] if vi < len(verdicts) else "other"
            vi += 1
            probes += 1
            trace.append(("probe", verdict, exit_try, try_no))
            if verdict == "ok":
                return {"exit": 0, "verdict": verdict, "probes": probes, "exits": exit_try, "trace": trace}
            if verdict != "other" or try_no >= probe_tries:
                break
            try_no += 1
        if verdict == "wall" and rotated and exit_try < max_exits:
            trace.append(("exhausted", exit_try))
            exit_try += 1
            continue
        return {"exit": 1, "verdict": verdict, "probes": probes, "exits": exit_try, "trace": trace}


def check(verdicts: list[str], rotations: list[bool], probe_tries: int = PROBE_TRIES, max_exits: int = MAX_EXITS) -> list[str]:
    """The properties on one run; one message per violated property."""
    out = heal(verdicts, rotations, probe_tries, max_exits)
    trace = out["trace"]
    problems = []
    probes = [t for t in trace if t[0] == "probe"]
    bounces = [t for t in trace if t[0] == "bounce"]
    exhausted = [t for t in trace if t[0] == "exhausted"]
    last = probes[-1][1] if probes else None

    if out["exit"] == 0 and last != "ok":
        problems.append("verified without an answering last probe")
    if out["exit"] == 1 and last == "ok":
        problems.append("failed although the last probe answered")
    if out["exit"] == 1 and out["verdict"] != last:
        problems.append("reported verdict is not the last probe's")

    per_exit: dict[int, int] = {}
    for t in probes:
        per_exit[t[2]] = per_exit.get(t[2], 0) + 1
    if any(n > probe_tries for n in per_exit.values()):
        problems.append("more probes on an exit than the budget allows")
    if len(bounces) != out["exits"] or len(bounces) > max_exits:
        problems.append("bounces do not match the exits tried, or too many exits")

    for i, t in enumerate(trace):
        if t[0] == "probe" and t[1] == "wall":
            nxt = [u for u in trace[i + 1:] if u[0] in ("probe", "exhausted")]
            if nxt and nxt[0][0] == "probe":
                problems.append("a probe on a walled exit is followed by another probe")
            if nxt and nxt[0][0] == "exhausted" and nxt[0][1] != t[2]:
                problems.append("the exhausted record names another exit")

    if out["exit"] == 1 and out["verdict"] == "other" and per_exit.get(out["exits"], 0) != probe_tries:
        problems.append("gave up with a probe budget left on the last exit")
    if out["exit"] == 1 and out["verdict"] == "wall":
        rotations = [t for t in trace if t[0] == "rotation"]
        if rotations[-1][1] and out["exits"] < max_exits:
            problems.append("gave up on a walled exit although a rotation was observed and exits remain")

    if len(exhausted) != len(bounces) - 1:
        problems.append("an exit given up without its exhausted record, or a record for none")
    for t in exhausted:
        bounce_index = trace.index(("bounce", t[1]))
        if not trace[bounce_index - 1][1]:
            problems.append("an exit was given up although no rotation was observed for it")
    return problems


# The scripted scenarios of verify/test_heal.sh: (name, the engine's answers,
# whether a rotation is observed per exit, what the real script did). Written
# here by hand from that check's expectations; `main` replays them.
SCENARIOS = [
    ("S1 first probe answers", ["ok"], [True], 0),
    ("S2 first probe fails empty, second answers", ["other", "ok"], [False], 0),
    ("S3 two probes fail, third answers", ["other", "other", "ok"], [False], 0),
    ("S4 probe budget exhausted", ["other"] * 4, [False], 1),
    ("S5 wall, no rotation", ["wall"], [False], 1),
    ("S6 rotation timeout, then a retried probe", ["other", "ok"], [False], 0),
    ("S7 rotation observed", ["ok"], [True], 0),
    ("S9 first exit at the wall, second answers", ["wall", "ok"], [True, True], 0),
    ("S10 exit budget exhausted (2 exits)", ["wall", "wall", "wall"], [True, True], 1),
]


def main() -> int:
    runs = 0
    failures: dict[str, int] = {}
    first: dict[str, tuple] = {}
    for length in range(0, MAX_EXITS * PROBE_TRIES + 1):
        for verdicts in itertools.product(VERDICTS, repeat=length):
            for exits in range(1, MAX_EXITS + 1):
                for rotations in itertools.product((True, False), repeat=exits):
                    runs += 1
                    for problem in check(list(verdicts), list(rotations)):
                        failures[problem] = failures.get(problem, 0) + 1
                        first.setdefault(problem, (verdicts, rotations))
    print(f"model runs visited: {runs} (every answer sequence up to {MAX_EXITS * PROBE_TRIES} probes, every rotation pattern up to {MAX_EXITS} exits)")
    for problem, count in sorted(failures.items()):
        v, r = first[problem]
        print(f"FAIL {problem}: {count} run(s); first on answers={list(v)} rotations={list(r)}")
    for name, verdicts, rotations, want in SCENARIOS:
        got = heal(verdicts, rotations)["exit"]
        if got != want:
            print(f"FAIL scenario {name}: model exit {got}, the script's {want}")
            failures["scenario"] = failures.get("scenario", 0) + 1
    if not failures:
        print(f"scenarios replayed: {len(SCENARIOS)}, each with the script's result")
        print("PASS: every property holds on every model run")
        return 0
    print(f"FAIL: {len(failures)} propert(ies) violated")
    return 1


if __name__ == "__main__":
    sys.exit(main())
