#!/usr/bin/env python3
"""Seed one real defect per property into throwaway copies and keep the red runs.

For each entry this plants a single edit in a `git archive HEAD` copy of one
file, runs the entry's check there, and writes the failing output to
verify/red/<id>.txt. The project tree is never seeded.

A check that stays green with its defect in place is reported as SURVIVED and
fails this script: that check is testing nothing. Before any defect is planted
the clean copy of every check must pass, and a red that is a traceback rather
than a reported violation is rejected as INVALID.

Usage:  python3 -I scripts/seed_red.py [id ...]
"""
from __future__ import annotations

import io
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROPS = "python3 -I verify/properties_evidence.py"
HEAL = f"UPSTREAM_START_SCRIPT={ROOT}/../sources/wazi-code-actions-template/.github/scripts/start_wazi_app.sh bash verify/test_heal.sh"
DOCTOR = "bash verify/test_doctor.sh"
PATTERNS = "bash verify/test_patterns.sh"
HARNESS = "bash verify/test_smoke_harness.sh"
HEAL_MODEL = "verify/heal_model.py"
MODEL = "python3 -I verify/heal_model.py"
EVENTS = "python3 -I scripts/test_events_evidence.py"

VERIFIER = "scripts/smoke_evidence.py"
LIFECYCLE = ".github/scripts/start_wazi_app.sh"
PATTERN_TABLE = ".github/scripts/rift_patterns.sh"
EVENTS_VALIDATOR = "scripts/events_evidence.py"
EVENTS_SH = ".github/scripts/rift_events.sh"
NEW_429 = """RIFT_RE_QUOTA_429='(^|[^0-9A-Za-z_])(429|rate[ _-]?limit)([^0-9A-Za-z_]|$).{0,80}(^|[^0-9A-Za-z_-])(free|quota)([^0-9A-Za-z_]|$)|(^|[^0-9A-Za-z_-])(free|quota)([^0-9A-Za-z_]|$).{0,80}(^|[^0-9A-Za-z_])(429|rate[ _-]?limit)([^0-9A-Za-z_]|$)'"""
AGENT_TASK = ".github/scripts/run_agent_task.sh"
FACTORY = ".github/scripts/factory_common.sh"
SMOKE_SH = ".github/scripts/wazi_quota_smoke.sh"
LIFECYCLE_DOCTOR = ".github/scripts/rift_doctor.sh"

# id, file, what the defect is, old text, new text, check command
DEFECTS = [
    dict(id="evidence-state", file=VERIFIER, cmd=PROPS,
         what="a fourth verdict status 'OK' instead of PASS",
         old='    status = "PASS" if not unanswered and not summary_wrong else "FAIL"',
         new='    status = "OK" if not unanswered and not summary_wrong else "FAIL"  # SEEDED'),
    dict(id="evidence-transition", file=VERIFIER, cmd=PROPS,
         what="PASS is returned with no reason at all",
         old='        reasons.append(f"all {evidence.calls} calls answered with their own marker")',
         new='        pass  # SEEDED: no reason on PASS'),
    dict(id="evidence-precondition", file=VERIFIER, cmd=PROPS,
         what="the stale-summary guard is removed (an aborted run's old summary is accepted)",
         old="        if not archived and outputs[seq] is not None and path.stat().st_mtime > summary_mtime:",
         new="        if False:  # SEEDED: stale guard removed"),
    dict(id="evidence-precondition-cap", file=VERIFIER, cmd=PROPS,
         what="the call-count cap is removed (an absurd count is looped over)",
         old="    if calls > MAX_CALLS:", new="    if False:  # SEEDED: cap removed"),
    dict(id="evidence-postcondition", file=VERIFIER, cmd=PROPS,
         what="the verdict ignores every summary contradiction (status looks only at unanswered calls)",
         old='    status = "PASS" if not unanswered and not summary_wrong else "FAIL"',
         new='    status = "PASS" if not unanswered else "FAIL"  # SEEDED: summary contradictions ignored'),
    dict(id="evidence-invariant", file=VERIFIER, cmd=PROPS,
         what="whole-line marker match weakened to a substring match",
         old="    return any(line.strip() == marker_for(seq) for line in plain.splitlines())",
         new="    return marker_for(seq) in plain  # SEEDED: substring, not whole line"),
    dict(id="evidence-liveness", file=VERIFIER, cmd=PROPS,
         what="judge() raises instead of returning on a missing output file",
         old='        return Verdict("UNVERIFIED", unanswered, reasons)',
         new='        raise RuntimeError("seeded: judge does not return on missing evidence")'),
    # phase 1: the heal
    # phase 1: the heal model (exhaustive)
    dict(id="model-bounded", file=HEAL_MODEL, cmd=MODEL,
         what="the modelled heal probes one time more per exit than the budget allows",
         old="""            if verdict != "other" or try_no >= probe_tries:
""",
         new="""            if verdict != "other" or try_no > probe_tries:  # SEEDED: one probe too many
"""),
    dict(id="model-next-exit-needs-rotation", file=HEAL_MODEL, cmd=MODEL,
         what="the modelled heal moves to the next exit although no rotation was observed",
         old="""        if verdict == "wall" and rotated and exit_try < max_exits:
""",
         new="""        if verdict == "wall" and exit_try < max_exits:  # SEEDED: a rotation is ignored
"""),
    dict(id="model-gives-up-only-when-it-must", file=HEAL_MODEL, cmd=MODEL,
         what="the modelled heal gives up on a walled exit although a rotation was observed and exits remain",
         old="""        if verdict == "wall" and rotated and exit_try < max_exits:
""",
         new="""        if False:  # SEEDED: a walled exit always ends the heal
"""),
    dict(id="model-verified-only-by-ok", file=HEAL_MODEL, cmd=MODEL,
         what="the modelled heal reports verified on any answer but other",
         old="""            if verdict == "ok":
                return {"exit": 0,""",
         new="""            if verdict != "other":  # SEEDED: a wall counts as verified
                return {"exit": 0,"""),
    dict(id="model-no-reprobe-on-walled-exit", file=HEAL_MODEL, cmd=MODEL,
         what="the modelled heal retries a probe on an exit that answered with the wall",
         old="""            if verdict != "other" or try_no >= probe_tries:
                break
""",
         new="""            if verdict != "wall" or try_no >= probe_tries:  # SEEDED: a wall is retried like a cold probe
                break
"""),
    dict(id="heal-gives-up", file=LIFECYCLE, cmd=HEAL,
         what="the heal probes once after a bounce and gives up (the template's phase-0 behaviour)",
         old='WAZI_HEAL_PROBE_TRIES="${WAZI_HEAL_PROBE_TRIES:-3}"', new='WAZI_HEAL_PROBE_TRIES="${WAZI_HEAL_PROBE_TRIES:-1}"  # SEEDED'),
    dict(id="heal-false-success", file=LIFECYCLE, cmd=HEAL,
         what="the heal reports verified on any verdict except the wall",
         old='''      if [ "$verdict" -eq 0 ]; then
        log "heal verified; $(egress_summary)"
''',
         new='''      if [ "$verdict" -ne 2 ]; then  # SEEDED: a failed probe counts as verified
        log "heal verified; $(egress_summary)"
'''),
    dict(id="heal-one-exit", file=LIFECYCLE, cmd=HEAL,
         what="the heal gives up after one walled exit (the behaviour that lost call 40 on GitHub)",
         old='WAZI_HEAL_MAX_EXITS="${WAZI_HEAL_MAX_EXITS:-3}"', new='WAZI_HEAL_MAX_EXITS="${WAZI_HEAL_MAX_EXITS:-1}"  # SEEDED'),
    dict(id="heal-reexit-without-rotation", file=LIFECYCLE, cmd=HEAL,
         what="the rotation baseline is re-read from the ledger at each exit, so a rotation that lands while the previous exit is probed never counts as new",
         old='''    rotated=1
    if ! wait_for_new_rotation "$baseline_ms"; then
''',
         new='''    baseline_ms="$(egress_last_rotation_ms)"; rotated=1  # SEEDED: the baseline is re-read per exit
    if ! wait_for_new_rotation "$baseline_ms"; then
'''),
    dict(id="rotation-by-count", file=LIFECYCLE, cmd=HEAL,
         what="a rotation is detected by the length of the rolling rotations[] window, which can shrink while the heal waits",
         old='''    stamps = [item.get("at") for item in (state.get("history") or []) if isinstance(item.get("at"), int)]
    if not stamps:
        stamps = [item for item in (state.get("rotations") or []) if isinstance(item, int)]
    print(max(stamps) if stamps else 0)
''',
         new='''    print(len(state.get("rotations") or []))  # SEEDED: the rolling count decides
'''),
    dict(id="heal-t0-before-begin-stamp", file=LIFECYCLE, cmd=HEAL,
         what="the heal's clock starts before its heal.begin line is stamped, so seconds includes the begin line's own field reads",
         old='''  rift_emit_egress heal.begin
  local t0; t0="${RIFT_LAST_TS:-$(date +%s%3N)}"
''',
         new='''  local t0; t0="$(date +%s%3N)"; rift_emit_egress heal.begin  # SEEDED: t0 before the stamp
'''),
    dict(id="events-stamp-after-reads", file=EVENTS_SH, cmd=HEAL,
         what="a duration line measures seconds before its slow field reads but is stamped after them",
         old='''  rotations="$(egress_rotations)"; transport="$(egress_transport)"; exit_ip="$(egress_exit_ip)"
  now="$(date +%s%3N)"
''',
         new='''  now="$(date +%s%3N)"  # SEEDED: measured before the reads, stamped after
  rotations="$(egress_rotations)"; transport="$(egress_transport)"; exit_ip="$(egress_exit_ip)"
'''),
    dict(id="heal-no-gateway-wait", file=LIFECYCLE, cmd=HEAL,
         what="the heal probes before the gateway carries traffic",
         old='''    bounce || return 1
    wait_for_gateway || true
    try=1
''',
         new='''    bounce || return 1
    try=1  # SEEDED: no gateway wait
'''),
    # phase 1: the pattern table
    dict(id="patterns-order", file=PATTERN_TABLE, cmd=PATTERNS,
         what="the quota check runs before the content-filter check",
         old='''  if printf '%s' "$text" | rift_matches - "$RIFT_RE_CONTENT_FILTER"; then echo filtered; return 0; fi
  if printf '%s' "$text" | rift_matches - "$RIFT_RE_FREE_LIMIT"; then echo wall; return 0; fi''',
         new='''  if printf '%s' "$text" | rift_matches - "$RIFT_RE_FREE_LIMIT"; then echo wall; return 0; fi  # SEEDED: order swapped
  if printf '%s' "$text" | rift_matches - "$RIFT_RE_CONTENT_FILTER"; then echo filtered; return 0; fi'''),
    dict(id="patterns-bare-429", file=PATTERN_TABLE, cmd=PATTERNS,
         what="a bare 429 counts as the wall",
         old=NEW_429, new="""RIFT_RE_QUOTA_429='(429|rate[ _-]?limit)'  # SEEDED: bare 429 counts"""),
    dict(id="patterns-429-unbounded", file=PATTERN_TABLE, cmd=PATTERNS,
         what="the 429 rule has no word boundary, so an engine event line with input 4291 beside flash-free reads as the wall",
         old=NEW_429,
         new="""RIFT_RE_QUOTA_429='(429|rate[ _-]?limit).{0,80}(free|quota)|(free|quota).{0,80}(429|rate[ _-]?limit)'  # SEEDED"""),
    dict(id="doctor-inline-regex", file=LIFECYCLE_DOCTOR, cmd=PATTERNS,
         what="the doctor's probe decides 'wall' with its own copy of the regex again",
         old='''  elif { cat "$out" "$err"; } | rift_is_wall -; then
''',
         new='''  elif { cat "$out" "$err"; } | grep -qiE 'free usage limit|provider\\.free-limit'; then  # SEEDED
'''),
    dict(id="agent-task-inline-regex", file=AGENT_TASK, cmd=PATTERNS,
         what="the agent task goes back to its own copy of the wall regex, where a bare 429 counts",
         old='''  rift_is_wall "$turn_event_log"
''',
         new='''  { grep -ahiE 'free usage limit|provider\\.free-limit|"429"|\\b429\\b' "$turn_event_log" 2>/dev/null || true; } | head -1 | grep -q .  # SEEDED
'''),
    dict(id="factory-inline-regex", file=FACTORY, cmd=PATTERNS,
         what="the factory library goes back to its own copy of the wall regex, where a bare 429 counts",
         old='''    | rift_is_wall -
''',
         new='''    | grep -qiE 'provider\\.free-limit|free.?limit|"429"|\\b429\\b' 2>/dev/null  # SEEDED
'''),
    dict(id="probe-inline-regex", file=LIFECYCLE, cmd=PATTERNS,
         what="the lifecycle probe decides 'wall' with its own copy of the regex again, where a bare 429 counts",
         old='''  if { cat "$out" "$err" 2>/dev/null; } | rift_is_wall -; then
''',
         new='''  if { cat "$out" "$err" 2>/dev/null; } | grep -qiE 'free usage limit|provider\\.free-limit|"429"|\\b429\\b'; then  # SEEDED
'''),
    # phase 1: the smoke harness guards
    dict(id="harness-no-stop-rule", file=SMOKE_SH, cmd=HARNESS,
         what="the smoke never stops on consecutive failures (phase-0 finding F6)",
         old='''  if [ "$CONSEC_FAILS" -ge "$WAZI_SMOKE_MAX_FAILS" ]; then
''',
         new='''  if [ "$CONSEC_FAILS" -ge 999999 ]; then  # SEEDED: no stop rule
'''),
    dict(id="harness-no-lock", file=SMOKE_SH, cmd=HARNESS,
         what="a second smoke run drives the app while a live run holds it",
         old='''    echo "::error:: another smoke run is active on this machine (pid $(cut -d' ' -f1 "$LOCK_DIR/pid"), folder $(cut -d' ' -f2- "$LOCK_DIR/pid")); two runs would drive one app." >&2
    exit 3
''',
         new='''    echo "::error:: another smoke run is active on this machine (pid $(cut -d' ' -f1 "$LOCK_DIR/pid"), folder $(cut -d' ' -f2- "$LOCK_DIR/pid")); two runs would drive one app." >&2
    :  # SEEDED: refuses in words only
'''),
    dict(id="harness-one-heal-per-call", file=SMOKE_SH, cmd=HARNESS,
         what="a call gets one heal only, so a call whose first heal finds no working exit is failed although a second heal would",
         old='''WAZI_SMOKE_HEAL_TRIES="${WAZI_SMOKE_HEAL_TRIES:-2}"
''',
         new='''WAZI_SMOKE_HEAL_TRIES="${WAZI_SMOKE_HEAL_TRIES:-1}"  # SEEDED
'''),
    dict(id="harness-events-incomplete", file=SMOKE_SH, cmd=HARNESS,
         what="a run whose event log is incomplete still says PASS",
         old='''[ "${EVENTS_BEGINS:-0}" -ge 1 ] && [ "${EVENTS_SUMMARIES:-0}" -ge 1 ] && EVENTS_COMPLETE=yes
''',
         new='''EVENTS_COMPLETE=yes  # SEEDED: never checked
'''),
    dict(id="events-run-without-begin", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts a run whose run.begin line never landed",
         old='''    if run_events[0].get("event") != "run.begin":
        problems.append("a run's first event is not run.begin")
''',
         new='''    pass  # SEEDED: a run may start anywhere
'''),
    dict(id="events-summary-calls-mismatch", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts a summary whose attempted count disagrees with the calls logged",
         old='''    if len(attempted) != summary.get("attempted"):
        problems.append(f"run.summary says attempted={summary.get('attempted')} but {len(attempted)} call(s) have a first attempt in the log")
''',
         new='''    pass  # SEEDED: attempted is not compared with the calls
'''),
    dict(id="harness-no-archive", file=SMOKE_SH, cmd=HARNESS,
         what="an older run's evidence stays in the folder and is mixed into the new run (phase-0 finding F5)",
         old='''    [ -e "$f" ] && mv "$f" "$ARCHIVE/" 2>/dev/null
''',
         new='''    :  # SEEDED: nothing is moved aside
'''),
    dict(id="harness-no-transient-retry", file=SMOKE_SH, cmd=HARNESS,
         what="a non-quota failure is not retried (phase-0 finding F2)",
         old='''  if [ "$verdict" -eq 3 ]; then
    printf 'call %3d: no answer for a non-quota reason; retrying once in %ss\\n' "$seq" "$WAZI_SMOKE_TRANSIENT_RETRY_S"
''',
         new='''  if [ "$verdict" -eq 99 ]; then  # SEEDED: no retry
    printf 'call %3d: no answer for a non-quota reason; retrying once in %ss\\n' "$seq" "$WAZI_SMOKE_TRANSIENT_RETRY_S"
'''),
    # phase 1: the doctor
    dict(id="doctor-only-unnormalised", file=LIFECYCLE_DOCTOR, cmd=DOCTOR,
         what="the doctor validates a check name in one spelling and dispatches on another, so --only Xvfb runs nothing and says all checks passed",
         old='''WANTED() { [ -z "$ONLY" ] || case ",$ONLY," in *",$(rift_norm "$1"),"*) return 0 ;; *) return 1 ;; esac; }
''',
         new='''WANTED() { [ -z "$ONLY" ] || case ",$ONLY," in *",${1// /-},"*) return 0 ;; *) return 1 ;; esac; }  # SEEDED: not normalised
'''),
    dict(id="heal-no-failed-on-bounce", file=LIFECYCLE, cmd=HEAL,
         what="a heal that fails inside its bounce never writes heal.failed",
         old='''      rift_emit_since heal.failed "$t0" "probes=$probes" "exits=$exit_try" "verdict=0" "reason=bounce" "burned_exits=$(egress_burned_exits)"
''',
         new='''      :  # SEEDED: the heal ends in the log only when a probe ran
'''),
    dict(id="start-no-failed-on-service", file=LIFECYCLE, cmd=HEAL,
         what="a start whose service never answers writes no start.failed",
         old='''    wait_for_service || { rift_emit_since start.failed "$t0" "passes=$WAZI_START_PASSES" "reason=service"; return 1; }
  fi
''',
         new='''    wait_for_service || return 1  # SEEDED: no start.failed before the passes
  fi
'''),
    dict(id="doctor-blind-staged-copy", file=LIFECYCLE_DOCTOR, cmd=DOCTOR,
         what="the doctor accepts any staged copy without comparing hashes",
         old='  a="$(sha "$staged")"; b="$(sha "$APP_CLI")"\n  if [ -n "$a" ] && [ "$a" = "$b" ]; then',
         new='  a="$(sha "$staged")"; b="$(sha "$APP_CLI")"\n  if true; then  # SEEDED: hash never compared'),
    # phase 1: the events validator
    dict(id="events-wall-no-rotation", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts a second probe on a walled exit with no new rotation in between",
         old="""            if probes and probes[-1].get("verdict") == "wall" and not rotated_since_wall:
                problems.append("a heal probe on a walled exit is followed by another probe without a new rotation")
""",
         new="""            pass  # SEEDED: probes on a walled exit are not checked for a rotation
"""),
    dict(id="events-exits-mismatch", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts an exits count that disagrees with the bounces logged",
         old="""            if "exits" in ev and ev["exits"] != bounces:
                problems.append(f"{name} says exits={ev['exits']} but {bounces} bounce(s) were logged")
""",
         new="""            pass  # SEEDED: exits is not compared with the bounces
"""),
    dict(id="events-silent-exhausted", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts a heal that gave up an exit without its heal.exhausted event",
         old="""            if len(exhausted) != max(bounces - 1, 0):
""",
         new="""            if False:  # SEEDED: a missing heal.exhausted is not noticed
"""),
    dict(id="events-false-verified", file=EVENTS_VALIDATOR, cmd=EVENTS,
         what="the validator accepts heal.verified without an answering probe",
         old='''            if name == "heal.verified" and (not probes or verdicts[-1] != "ok"):
                problems.append("heal.verified without a last heal probe that answered")''',
         new='''            pass  # SEEDED: verified is not checked against the probes'''),
]
# Redundancy note (phase 0): the three arithmetic checks in judge() imply one
# another, so disabling any ONE alone changes nothing observable.


def archive_to(dest: Path) -> None:
    data = subprocess.run(["git", "archive", "HEAD"], cwd=ROOT, check=True, capture_output=True).stdout
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        tar.extractall(dest, filter="data")


def run_check(cmd: str, cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, shell=True, capture_output=True, text=True, timeout=900)


def head() -> str:
    return subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def main(argv: list[str]) -> int:
    wanted = set(argv[1:])
    entries = [d for d in DEFECTS if not wanted or d["id"] in wanted]
    red_dir = ROOT / "verify" / "red"
    red_dir.mkdir(parents=True, exist_ok=True)
    # Control first: every check must pass on the UNSEEDED archive copy.
    for cmd in sorted({d["cmd"] for d in entries}):
        with tempfile.TemporaryDirectory(prefix="red-control-") as tmp:
            archive_to(Path(tmp))
            control = run_check(cmd, Path(tmp))
            if control.returncode != 0:
                print(f"CONTROL FAILED: `{cmd}` does not pass on HEAD; refusing to seed.")
                print((control.stdout + control.stderr)[-1500:])
                return 3
            last = (control.stdout.strip().splitlines() or ["pass"])[-1]
            print(f"control: `{cmd}` passes on the clean copy ({last[:90]})")
    survived: list[str] = []
    for d in entries:
        with tempfile.TemporaryDirectory(prefix=f"red-{d['id']}-") as tmp:
            archive_to(Path(tmp))
            target = Path(tmp) / d["file"]
            source = target.read_text()
            if source.count(d["old"]) != 1:
                print(f"{d['id']}: cannot seed, anchor found {source.count(d['old'])} times in {d['file']}")
                return 2
            target.write_text(source.replace(d["old"], d["new"]))
            proc = run_check(d["cmd"], Path(tmp))
            out = proc.stdout + proc.stderr
            if proc.returncode == 0:
                print(f"SURVIVED  {d['id']}: the check stayed green with '{d['what']}'")
                survived.append(d["id"])
                continue
            if "Traceback" in out and not re.search(r"^(FAIL|ERROR):", out, re.M):
                print(f"INVALID   {d['id']}: the check crashed instead of reporting a violation")
                print(out[-800:])
                return 4
            header = [
                f"# red run for {d['id']}, seeded by scripts/seed_red.py from {head()}",
                f"# defect: {d['what']}",
                f"# file: {d['file']}",
                f"# command (in a git-archive copy): {d['cmd']}",
                f"# exit: {proc.returncode}",
                "",
            ]
            lines = [l.strip() for l in out.splitlines() if "FAIL" in l and ":" in l]
            first = (lines[0] if lines else "the check exited non-zero; see its output below")
            # One line at column 0 that starts with FAIL: what the ledger tool reads as
            # proof that this run shows the check failing (verify/red/<id>.txt).
            body = f"FAIL {d['id']} (exit {proc.returncode}): {first}\n" + out
            (red_dir / f"{d['id']}.txt").write_text("\n".join(header) + body)
            print(f"red       {d['id']}: exit {proc.returncode} — {first[:110]}")
    if survived:
        print(f"\n{len(survived)} check(s) survived their defect: {', '.join(survived)}")
        return 1
    print(f"\nall {len(entries)} checks went red on their seeded defect; red files in verify/red/")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
