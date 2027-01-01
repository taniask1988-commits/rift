#!/usr/bin/env bash
# The heal, driven through the REAL start_wazi_app.sh on a scripted fake engine.
#
# This is the one thing that must not break in phase 1: a heal must report
# success only after a probe that answered, and must not give up on an engine
# that answers on the next probe. Every scenario below runs our script and the
# unmodified upstream template (sources/wazi-code-actions-template @ c909c57e)
# on the same fake machine, so each row shows what the template did and what
# RIFT does.
#
# Run:  bash verify/test_heal.sh [-v]
# Exit: 0 when every expectation holds; 1 otherwise.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OURS="$ROOT/.github/scripts/start_wazi_app.sh"
UPSTREAM="${UPSTREAM_START_SCRIPT:-$ROOT/../sources/wazi-code-actions-template/.github/scripts/start_wazi_app.sh}"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1
FAKE_PORT="${FAKE_PORT:-48123}"

if [ ! -f "$UPSTREAM" ]; then
  echo "upstream template not found at $UPSTREAM (clone ranigain2-web/wazi-code-actions-template into sources/)"; exit 2
fi
# The template stops the app with a literal `pkill -f "ai\.wazicode"`. Run it on a
# copy whose ONLY change is that pattern, pointed at the fake app, so this
# comparison can never stop a real Wazi app running on this machine.
UPSTREAM_REAL="$UPSTREAM"
UPSTREAM="$(mktemp /tmp/upstream-start.XXXXXX.sh)"
sed 's/ai\\\.wazicode/ai\\.wazicode-fake/g' "$UPSTREAM_REAL" > "$UPSTREAM"
if ! grep -q 'wazicode-fake' "$UPSTREAM"; then
  echo "could not point the upstream copy at the fake app; refusing to run"; exit 2
fi
if [ "$(sed 's/-fake//g' "$UPSTREAM" | md5sum | cut -d' ' -f1)" != "$(md5sum < "$UPSTREAM_REAL" | cut -d' ' -f1)" ]; then
  echo "the upstream copy differs from the template beyond the fake-app suffix; refusing to run"; exit 2
fi
echo "upstream reference: the template with its app process pattern suffixed -fake (no other change)"

T="$(mktemp -d /tmp/rift-heal-test.XXXXXX)"
HTTP_PID=""; XVFB_DISPLAY=":98"
cleanup() {
  pkill -f "ai\.wazicode-fake" 2>/dev/null
  [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null
  pkill -f "Xvfb $XVFB_DISPLAY" 2>/dev/null
  rm -rf "$T" "$UPSTREAM"
}
trap cleanup EXIT

# --- the fake machine (layout, fake engine and app, service port) --------------
. "$ROOT/verify/fake_machine.sh"
fake_machine_make "$T" "$FAKE_PORT"
HTTP_PID="$FAKE_HTTP_PID"

run_env() {  # run_env <script> <events-file> <verdicts...>
  local script="$1" events="$2"; shift 2
  printf '%s\n' "$@" > "$T/verdicts"; : > "$T/engine.log"; : > "$events"
  [ -e "$T/rotate-now" ] && [ "${KEEP_ROTATE_TRIGGER:-0}" -ne 1 ] && rm -f "$T/rotate-now"
  cat > "$T/home/.config/ai.wazicode.desktop/egress/egress.json" <<'JSON'
{"routing": true, "autoRotate": true, "gatewayPort": 48124, "rotations": [], "history": [], "buckets": {}}
JSON
  rm -f "$T/rotate-keep"; [ -n "${FAKE_ROTATION_KEEP:-}" ] && echo "$FAKE_ROTATION_KEEP" > "$T/rotate-keep"
  if [ "${FAKE_EGRESS_SEED:-0}" -eq 1 ]; then
    # A long-lived machine: twelve rotations older than the rolling window keeps.
    python3 - "$T/home/.config/ai.wazicode.desktop/egress/egress.json" <<'PY2'
import json, sys, time
path = sys.argv[1]
state = json.load(open(path))
old = int(time.time() * 1000) - 3_600_000
state["rotations"] = [old + i for i in range(12)]
state["history"] = [{"at": old + i, "transport": "fake", "ip": "203.0.113.1", "ok": True} for i in range(12)]
json.dump(state, open(path, "w"))
PY2
  fi
  env -i $(fake_machine_env "$T" "$FAKE_PORT" "$events") \
      bash "$script" "${HEAL_ARGS:-heal}" > "$T/stdout" 2> "$T/stderr"
  local rc=$?
  if [ "$VERBOSE" -eq 1 ]; then
    echo "    --- $(basename "$script") exit $rc ---"; sed 's/^/    out: /' "$T/stdout" | head -12; sed 's/^/    err: /' "$T/stderr" | head -8
  fi
  # Keep what this run left behind, so a failure on another machine can be
  # read from its log: the script's text, the events, the engine's calls, the
  # ledger, the fake app's processes and the trigger files.
  RUN_N=$((RUN_N+1)); local cap="$T/runs/$(printf '%02d' "$RUN_N")-$(basename "$events" .jsonl)"
  mkdir -p "$cap"
  cp "$T/stdout" "$T/stderr" "$T/verdicts" "$T/engine.log" "$cap/" 2>/dev/null
  cp "$events" "$cap/events.jsonl" 2>/dev/null
  cp "$T/home/.config/ai.wazicode.desktop/egress/egress.json" "$cap/" 2>/dev/null
  cp "$T/app.log" "$cap/" 2>/dev/null
  { ps -eo pid,ppid,etimes,args | grep -E 'fake_app|ai\.wazicode' | grep -v grep; ls -la "$T" | grep -E 'rotate|verdicts'; } > "$cap/state.txt" 2>&1
  LAST_RUNS_LIST="$cap${LAST_RUNS_LIST:+$'\n'$LAST_RUNS_LIST}"
  return $rc
}

probes() { grep -c . "$T/engine.log"; }
event_field() {  # event_field <events-file> <event> <key> -> value of the last such event
  python3 -c '
import json, sys
path, event, key = sys.argv[1:4]
last = None
for line in open(path):
    d = json.loads(line)
    if d.get("event") == event:
        last = d
print("" if last is None else last.get(key, ""))
' "$1" "$2" "$3"
}

PASS=0; FAIL=0; RUN_N=0; LAST_RUNS_LIST=""
expect() {  # expect <label> <got> <want>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   $1: $2"
  else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', want '$3'"; fi
}

echo "=== heal scenarios: ours (phase 1) vs upstream template c909c57e, same fake machine ==="
# Warm the fake machine up: the first launch on a fresh machine takes the start
# path, not the heal path. Every heal scenario below then finds the app running.
run_env "$OURS" "$T/warm.jsonl" ok >/dev/null 2>&1

# S1: the engine answers the first probe. Text must be byte-identical to the template's.
run_env "$UPSTREAM" "$T/up.jsonl" ok; up_rc=$?; cp "$T/stdout" "$T/up.out"; cp "$T/stderr" "$T/up.err"
run_env "$OURS" "$T/ours.jsonl" ok; ours_rc=$?
echo "S1 first probe answers"
expect "exit (ours)" "$ours_rc" "0"
expect "exit (upstream)" "$up_rc" "0"
expect "stdout byte-identical to upstream" "$(cmp -s "$T/stdout" "$T/up.out" && echo yes || echo no)" "yes"
expect "stderr byte-identical to upstream" "$(cmp -s "$T/stderr" "$T/up.err" && echo yes || echo no)" "yes"
expect "probes made" "$(probes)" "1"
expect "event heal.verified probes" "$(event_field "$T/ours.jsonl" heal.verified probes)" "1"

# S2: the phase-0 F1 signature: first probe after the bounce fails with nothing printed, second answers.
run_env "$UPSTREAM" "$T/up.jsonl" other ok; up_rc=$?
run_env "$OURS" "$T/ours.jsonl" other ok; ours_rc=$?
echo "S2 first probe fails empty, second answers (finding F1)"
expect "exit (ours)" "$ours_rc" "0"
expect "exit (upstream, the template gives up)" "$up_rc" "1"
expect "probes made (ours)" "$(probes)" "2"
expect "event heal.verified probes" "$(event_field "$T/ours.jsonl" heal.verified probes)" "2"
expect "retry line printed once" "$(grep -c 'retrying in' "$T/stdout")" "1"
expect "heal verified printed" "$(grep -c 'heal verified' "$T/stdout")" "1"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"
# The gateway wait must happen after the bounce and before the first heal probe.
expect "gateway check precedes the first heal probe" "$(python3 - "$T/ours.jsonl" <<'PY'
import json, sys
events = [json.loads(l) for l in open(sys.argv[1])]
bounce = next(i for i, e in enumerate(events) if e["event"] == "bounce.begin")
gateway = next((i for i, e in enumerate(events) if e["event"].startswith("gateway.") and i > bounce), None)
probe = next((i for i, e in enumerate(events) if e["event"] == "probe" and e.get("phase") == "heal"), None)
print("yes" if gateway is not None and probe is not None and bounce < gateway < probe else "no")
PY
)" "yes"

# S3: two cold probes, then an answer.
run_env "$OURS" "$T/ours.jsonl" other other ok; ours_rc=$?
echo "S3 two probes fail, third answers"
expect "exit (ours)" "$ours_rc" "0"
expect "probes made" "$(probes)" "3"
expect "event heal.verified probes" "$(event_field "$T/ours.jsonl" heal.verified probes)" "3"

# S4: the probe budget is exhausted: four cold probes, budget three -> failed, not verified.
run_env "$OURS" "$T/ours.jsonl" other other other other; ours_rc=$?
echo "S4 probe budget exhausted (3 tries, engine answers on the 4th)"
expect "exit (ours)" "$ours_rc" "1"
expect "probes made" "$(probes)" "3"
expect "heal verified printed" "$(grep -c 'heal verified' "$T/stdout")" "0"
expect "event heal.failed probes" "$(event_field "$T/ours.jsonl" heal.failed probes)" "3"
expect "event heal.failed verdict" "$(event_field "$T/ours.jsonl" heal.failed verdict)" "3"
expect "event heal.verified absent" "$(grep -c '"event":"heal.verified"' "$T/ours.jsonl")" "0"

# S5: the probe answers with the wall and no rotation was observed: there is no
# next exit to move to, so the heal ends as the template's does, with the same text.
run_env "$UPSTREAM" "$T/up.jsonl" wall; up_rc=$?; cp "$T/stdout" "$T/up.out"
run_env "$OURS" "$T/ours.jsonl" wall; ours_rc=$?
echo "S5 wall with no rotation observed (no next exit; upstream's text plus the burned-exit count)"
expect "exit (ours)" "$ours_rc" "1"
expect "exit (upstream)" "$up_rc" "1"
expect "stdout identical to upstream apart from the burned-exit clause" "$(sed -E 's/; burned_exits=[0-9]+//' "$T/stdout" | cmp -s - "$T/up.out" && echo yes || echo no)" "yes"
expect "failure line names the burned exits" "$(grep -c 'verdict=2); .*burned_exits=0' "$T/stdout")" "1"
expect "event heal.failed burned_exits" "$(event_field "$T/ours.jsonl" heal.failed burned_exits)" "0"
expect "probes made" "$(probes)" "1"
expect "event heal.failed verdict" "$(event_field "$T/ours.jsonl" heal.failed verdict)" "2"

# S6: no rotation within the wait: the template's fallback bounce, then a retried probe.
WAZI_ROTATION_WAIT_S=1 run_env "$OURS" "$T/ours.jsonl" other ok; ours_rc=$?
echo "S6 rotation timeout, then a probe that needs a retry"
expect "exit (ours)" "$ours_rc" "0"
expect "rotation timeout printed" "$(grep -c 'no new egress rotation observed' "$T/stdout")" "1"
expect "event rotation.timeout" "$(grep -c '"event":"rotation.timeout"' "$T/ours.jsonl")" "1"
expect "event heal.verified probes" "$(event_field "$T/ours.jsonl" heal.verified probes)" "2"

# S7: a rotation is observed. The fake app appends one when the trigger file appears;
# the trigger fires 2 s into the heal, as a real rotation arrives after the wall hit
# (firing it earlier would land before the heal reads its baseline count).
( sleep 2; : > "$T/rotate-now" ) &
TRIGGER_PID=$!
KEEP_ROTATE_TRIGGER=1 WAZI_ROTATION_WAIT_S=10 run_env "$OURS" "$T/ours.jsonl" ok; ours_rc=$?
wait "$TRIGGER_PID" 2>/dev/null
echo "S7 rotation observed"
expect "exit (ours)" "$ours_rc" "0"
expect "rotation completed printed" "$(grep -c 'rotation completed' "$T/stdout")" "1"
expect "event rotation.observed to" "$(event_field "$T/ours.jsonl" rotation.observed to)" "1"
expect "event rotation.observed exit_ip" "$(event_field "$T/ours.jsonl" rotation.observed exit_ip)" "203.0.113.1"

# S9: finding F7. The exit the first rotation lands on already answers with the
# wall (GitHub run 53088972289, call 40). The heal must move to the next
# rotation, bounce again and verify there. The first rotation comes from a
# trigger 2 s in; every later one is requested by the probe that answers wall
# (FAKE_WALL_ROTATES) and has landed before that probe's answer returns, so the
# next rotation is always there while the heal is still on the walled exit: a
# heal that re-reads its baseline per exit misses it every time (seed
# heal-reexit-without-rotation), where a rotation that landed at a random moment
# after the answer let that defect through by timing.
# The template gives up on the first exit and loses the call.
run_env "$UPSTREAM" "$T/up.jsonl" wall ok; up_rc=$?
( sleep 2; : > "$T/rotate-now" ) &
TRIGGER_PID=$!
KEEP_ROTATE_TRIGGER=1 FAKE_WALL_ROTATES=1 WAZI_ROTATION_WAIT_S=20 run_env "$OURS" "$T/ours.jsonl" wall ok; ours_rc=$?
wait "$TRIGGER_PID" 2>/dev/null
echo "S9 the first exit is already at the wall (finding F7): move to the next rotation"
expect "exit (ours)" "$ours_rc" "0"
expect "exit (upstream, the template gives up)" "$up_rc" "1"
expect "probes made" "$(probes)" "2"
expect "heal verified printed" "$(grep -c 'heal verified' "$T/stdout")" "1"
expect "already-at-the-wall line printed once" "$(grep -c 'is already at the free-tier wall' "$T/stdout")" "1"
expect "event heal.verified exits" "$(event_field "$T/ours.jsonl" heal.verified exits)" "2"
expect "event heal.verified probes" "$(event_field "$T/ours.jsonl" heal.verified probes)" "2"
expect "event heal.exhausted exits" "$(event_field "$T/ours.jsonl" heal.exhausted exits)" "1"
expect "event heal.exhausted max_exits" "$(event_field "$T/ours.jsonl" heal.exhausted max_exits)" "3"
expect "two bounces" "$(grep -c '"event":"bounce.begin"' "$T/ours.jsonl")" "2"
expect "two rotations observed" "$(grep -c '"event":"rotation.observed"' "$T/ours.jsonl")" "2"
expect "rotation, wall probe, next rotation, next probe, verified (in that order)" "$(python3 - "$T/ours.jsonl" <<'PY'
import json, sys
events = [json.loads(l) for l in open(sys.argv[1])]
heal = [e for e in events if e["event"] in ("probe", "rotation.observed", "heal.verified") and e.get("phase", "heal") == "heal"]
names = ["wall" if e["event"] == "probe" and e["verdict"] == "wall" else e["event"] for e in heal]
print(" ".join(names))
PY
)" "rotation.observed wall rotation.observed probe heal.verified"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"

# S10: every exit is at the wall and the exit budget (2 here) runs out: failed,
# with exactly one bounce per allowed exit, and no third probe.
( sleep 2; : > "$T/rotate-now" ) &
TRIGGER_PID=$!
KEEP_ROTATE_TRIGGER=1 FAKE_WALL_ROTATES=1 WAZI_ROTATION_WAIT_S=20 WAZI_HEAL_MAX_EXITS=2 run_env "$OURS" "$T/ours.jsonl" wall wall wall wall; ours_rc=$?
wait "$TRIGGER_PID" 2>/dev/null
echo "S10 exit budget exhausted (2 exits, all at the wall)"
expect "exit (ours)" "$ours_rc" "1"
expect "probes made (one per exit)" "$(probes)" "2"
expect "bounces (one per exit)" "$(grep -c '"event":"bounce.begin"' "$T/ours.jsonl")" "2"
expect "event heal.failed exits" "$(event_field "$T/ours.jsonl" heal.failed exits)" "2"
expect "event heal.failed verdict" "$(event_field "$T/ours.jsonl" heal.failed verdict)" "2"
expect "event heal.exhausted count (one per given-up exit)" "$(grep -c '"event":"heal.exhausted"' "$T/ours.jsonl")" "1"
expect "event heal.verified absent" "$(grep -c '"event":"heal.verified"' "$T/ours.jsonl")" "0"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"

# S11: a slow machine. The egress readers start python3; a shim that answers
# 0.3 s late for the first two seconds of the run makes the heal's first reads
# slow and its last ones fast, as on a cold GitHub runner (run 53088972289,
# where heal.seconds disagreed with the timestamps by 0.9 s). Every seconds
# must still agree with the timestamps of its own line.
mkdir -p "$T/slowbin"
printf '#!/usr/bin/env bash\n[ "$(date +%%s)" -lt %s ] && sleep 0.3\nexec %s "$@"\n' \
  "$(( $(date +%s) + 2 ))" "$(command -v python3)" > "$T/slowbin/python3"
chmod +x "$T/slowbin/python3"
SLOW_PATH_PREFIX="$T/slowbin" run_env "$OURS" "$T/ours.jsonl" other ok; ours_rc=$?
echo "S11 slow machine: seconds agree with the line's own timestamp"
expect "exit (ours)" "$ours_rc" "0"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"
expect "heal verified" "$(grep -c '"event":"heal.verified"' "$T/ours.jsonl")" "1"

# S12: the mirror image: fast at the start, slow from the second second on, so
# the heal's ending line is the one written after slow field reads.
mkdir -p "$T/slowbin2"
printf '#!/usr/bin/env bash\n[ "$(date +%%s)" -ge %s ] && sleep 0.3\nexec %s "$@"\n' \
  "$(( $(date +%s) + 2 ))" "$(command -v python3)" > "$T/slowbin2/python3"
chmod +x "$T/slowbin2/python3"
SLOW_PATH_PREFIX="$T/slowbin2" run_env "$OURS" "$T/ours.jsonl" other ok; ours_rc=$?
echo "S12 slow at the end: seconds agree with the line's own timestamp"
expect "exit (ours)" "$ours_rc" "0"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"
expect "heal verified" "$(grep -c '"event":"heal.verified"' "$T/ours.jsonl")" "1"

# S13: the rolling window shrinks while the heal waits. The app's rotations[]
# is a rolling one-hour window: on a long-lived machine old entries drop out,
# so the count can fall while a rotation lands (sandbox, 2027-01-01 06:09 UTC:
# 12 -> 1 with a rotation 112 s into the wait). The heal must still see it.
( sleep 2; : > "$T/rotate-now" ) &
TRIGGER_PID=$!
KEEP_ROTATE_TRIGGER=1 FAKE_EGRESS_SEED=1 FAKE_ROTATION_KEEP=2 WAZI_ROTATION_WAIT_S=20 run_env "$OURS" "$T/ours.jsonl" ok; ours_rc=$?
wait "$TRIGGER_PID" 2>/dev/null
echo "S13 the rolling rotation count shrinks while the heal waits"
expect "exit (ours)" "$ours_rc" "0"
expect "rotation completed printed" "$(grep -c 'rotation completed (count 12 -> 2)' "$T/stdout")" "1"
expect "no timeout declared" "$(grep -c 'no new egress rotation observed' "$T/stdout")" "0"
expect "event rotation.observed" "$(grep -c '"event":"rotation.observed"' "$T/ours.jsonl")" "1"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"

# S14: the bounce itself fails, because the engine's service never answers. The
# heal must still end in the event log (review round 2, F3), and so must a start.
kill "$HTTP_PID" 2>/dev/null; wait "$HTTP_PID" 2>/dev/null
run_env "$OURS" "$T/ours.jsonl" ok; ours_rc=$?
echo "S14 the bounce fails: the heal ends with heal.failed, reason bounce"
expect "exit (ours)" "$ours_rc" "1"
expect "event heal.failed reason" "$(event_field "$T/ours.jsonl" heal.failed reason)" "bounce"
expect "event heal.failed verdict" "$(event_field "$T/ours.jsonl" heal.failed verdict)" "0"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/ours.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"
HEAL_ARGS=start run_env "$OURS" "$T/start.jsonl" ok; ours_rc=$?
echo "S14b the service never answers: the start ends with start.failed, reason service"
expect "exit (ours)" "$ours_rc" "1"
expect "event start.failed reason" "$(event_field "$T/start.jsonl" start.failed reason)" "service"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$T/start.jsonl" >/dev/null 2>&1 && echo yes || echo no)" "yes"
python3 -m http.server "$FAKE_PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
HTTP_PID=$!
sleep 1
run_env "$OURS" "$T/warm2.jsonl" ok >/dev/null 2>&1

# S8: events never leak a gateway URL or password.
echo "S8 events carry no credential"
run_env "$OURS" "$T/ours.jsonl" other ok >/dev/null 2>&1
expect "no proxyUrl in events" "$(grep -c 'proxyUrl\|wazi:wazi@' "$T/ours.jsonl")" "0"

echo "=== $PASS expectations hold, $FAIL failed ==="
# The runs a failure left behind are printed for a person at a terminal and on
# CI; a seeded red run keeps only its failing lines.
if [ "$FAIL" -ne 0 ] && { [ -t 1 ] || [ "${CI:-}" = "true" ]; }; then
  # The last six runs, newest first, as each left the fake machine.
  printf '%s\n' "$LAST_RUNS_LIST" | head -6 | while IFS= read -r cap; do
    echo "--- run $(basename "$cap") ---"
    sed 's/^/    out: /' "$cap/stdout" | tail -14
    sed 's/^/    err: /' "$cap/stderr" | tail -4
    echo "    engine calls: $(tr '\n' ' ' < "$cap/engine.log")"
    echo "    ledger: $(cut -c1-400 "$cap/egress.json")"
    sed 's/^/    state: /' "$cap/state.txt"
    [ -s "$cap/app.log" ] && sed 's/^/    app log: /' "$cap/app.log" | tail -4
    echo "    events: $(python3 -c '
import json, sys
for line in open(sys.argv[1]):
    d = json.loads(line)
    extra = {k: d[k] for k in ("probes", "exits", "verdict", "reason", "waited_s", "seconds") if k in d}
    print(d["event"] + (" " + json.dumps(extra) if extra else ""))
' "$cap/events.jsonl" 2>/dev/null | tr '\n' ';')"
  done
fi
[ "$FAIL" -eq 0 ]
