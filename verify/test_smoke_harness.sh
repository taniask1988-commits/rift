#!/usr/bin/env bash
# The smoke harness's own guards, driven through the REAL wazi_quota_smoke.sh on
# the fake machine (verify/fake_machine.sh), with the real start_wazi_app.sh
# answering its heal calls.
#
#   H1 control         five calls answer                        -> PASS, 5/5
#   H2 wall, heal      call 1 meets the wall, the heal verifies, the same call
#                      answers                                  -> PASS, 4 ok + 1 healed
#   H3 transient       call 1 fails for a non-quota reason, its one retry
#                      answers (finding F2)                    -> PASS, one call.retry
#   H4 stop rule       every call fails (finding F6)           -> stopped after 3, FAIL
#   H5 lock            a live run holds the app (any folder)    -> refused, no call made
#   H6 archive         an older run's files are in the folder (finding F5)
#                                                               -> moved aside first, never mixed in
#   H7 events blocked  the event log cannot be written           -> FAIL, the summary says so
#
# Run:  bash verify/test_smoke_harness.sh [-v]
# Exit: 0 when every expectation holds; 1 otherwise.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SMOKE="$ROOT/.github/scripts/wazi_quota_smoke.sh"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1
FAKE_PORT="${FAKE_HARNESS_PORT:-48125}"
export FAKE_MACHINE_DISPLAY=":97"

T="$(mktemp -d /tmp/rift-harness-test.XXXXXX)"
cleanup() {
  pkill -f "ai\.wazicode-fake" 2>/dev/null
  fake_machine_stop
  pkill -f "Xvfb $FAKE_MACHINE_DISPLAY" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT

. "$ROOT/verify/fake_machine.sh"
fake_machine_make "$T" "$FAKE_PORT"
RUN="$T/run"; ARCHIVE="$T/archive"; EVENTS="$RUN/events.jsonl"

run_smoke() {  # run_smoke <verdicts...> ; sets OUT, RC ; env knobs pass through
  printf '%s\n' "$@" > "$T/verdicts"; : > "$T/engine.log"
  cat > "$T/home/.config/ai.wazicode.desktop/egress/egress.json" <<'JSON'
{"routing": true, "autoRotate": true, "gatewayPort": 48124, "rotations": [], "history": [], "buckets": {}}
JSON
  OUT="$(env -i $(fake_machine_env "$T" "$FAKE_PORT" "$EVENTS") \
        RIFT_ARCHIVE_ROOT="$ARCHIVE" WAZI_SMOKE_CALLS=5 WAZI_SMOKE_CALL_TIMEOUT=20 \
        WAZI_SMOKE_TRANSIENT_RETRY_S="${WAZI_SMOKE_TRANSIENT_RETRY_S:-0}" \
        ${WAZI_SMOKE_MAX_FAILS:+"WAZI_SMOKE_MAX_FAILS=$WAZI_SMOKE_MAX_FAILS"} \
        ${RIFT_SMOKE_LOCK_DIR:+"RIFT_SMOKE_LOCK_DIR=$RIFT_SMOKE_LOCK_DIR"} \
        ${WAZI_SMOKE_HEAL_TRIES:+"WAZI_SMOKE_HEAL_TRIES=$WAZI_SMOKE_HEAL_TRIES"} \
        bash "$SMOKE" 2>&1)"
  RC=$?
  if [ "$VERBOSE" -eq 1 ]; then printf '%s\n' "$OUT" | sed 's/^/    | /'; fi
}
summary_line() { printf '%s\n' "$OUT" | grep -E "^$1:" | head -1; }
summary_value() { summary_line "$1" | sed -E "s/^$1: //"; }
event_count() { grep -c "\"event\":\"$1\"" "$EVENTS" 2>/dev/null || true; }

PASS=0; FAIL=0
expect() {  # expect <label> <got> <want>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   $1: $2"
  else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', want '$3'"; fi
}

echo "=== smoke harness guards: the real smoke script on the fake machine ==="

# The app must be running for a heal to take the heal path: start it once.
printf 'ok\n' > "$T/verdicts"
env -i $(fake_machine_env "$T" "$FAKE_PORT" "$T/warm.jsonl") bash "$ROOT/.github/scripts/start_wazi_app.sh" start >/dev/null 2>&1

echo "H1 control: five calls answer"
run_smoke ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "0"
expect "calls_ok" "$(summary_value calls_ok)" "5/5"
expect "verdict" "$(printf '%s\n' "$OUT" | grep -c 'VERDICT: PASS')" "1"
expect "summary names the events file" "$(summary_line events_file)" "events_file: $EVENTS"
expect "summary counts the answered calls" "$(summary_value calls_answered)" "5/5"
expect "summary says the events are complete" "$(summary_value events_complete | cut -c1-2)" "ye"
expect "no event line repeats a field" "$(python3 -I - "$EVENTS" <<'PY'
import json, sys
def repeats(pairs):
    keys = [k for k, _ in pairs]
    return len(keys) != len(set(keys))
n = 0
for line in open(sys.argv[1]):
    try:
        n += bool(json.loads(line, object_pairs_hook=repeats))
    except ValueError:
        pass
print(n)
PY
)" "0"
expect "stopped_early" "$(summary_value stopped_early)" "no"
expect "engine runs" "$(grep -c . "$T/engine.log")" "5"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$EVENTS" >/dev/null 2>&1 && echo yes || echo no)" "yes"

echo "H2 wall, heal, same call answers"
# call 1 walls; the heal's probe, the retried call 1 and calls 2-5 answer: 7 verdicts.
run_smoke wall ok ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "0"
expect "calls_ok" "$(summary_value calls_ok)" "4/5"
expect "calls_healed_after_rotation" "$(summary_value calls_healed_after_rotation)" "1"
expect "verdict" "$(printf '%s\n' "$OUT" | grep -c 'VERDICT: PASS')" "1"
expect "wall.hit, heal.begin, probe, heal.verified, then call 1 again, in that order" "$(python3 -I - "$EVENTS" <<'PY'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
names = [e["event"] + (f"(seq {e['seq']}, attempt {e['attempt']})" if e["event"] == "call" else "") for e in ev]
i = names.index("wall.hit")
order = [i, names.index("heal.begin"), names.index("probe"), names.index("heal.verified"), names.index("call(seq 1, attempt 1)", i + 1)]
print("yes" if names[i - 1] == "call(seq 1, attempt 1)" and order == sorted(order) else "no")
PY
)" "yes"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$EVENTS" >/dev/null 2>&1 && echo yes || echo no)" "yes"

echo "H3 transient failure is retried once (finding F2)"
run_smoke other ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "0"
expect "calls_ok" "$(summary_value calls_ok)" "5/5"
expect "one call.retry event" "$(event_count call.retry)" "1"
expect "engine runs (1 failed, 1 retry, 4 calls)" "$(grep -c . "$T/engine.log")" "6"
expect "retry line printed once" "$(printf '%s\n' "$OUT" | grep -c 'retrying once')" "1"

echo "H4 stop rule: three failures in a row stop the run (finding F6)"
run_smoke other other other other other other other other; rc=$RC
expect "exit" "$rc" "1"
expect "calls_failed" "$(summary_value calls_failed)" "3"
expect "stopped_early" "$(printf "%s\n" "$OUT" | grep -c "^stopped_early: yes")" "1"
expect "run.stopped event at call 3" "$(grep -c '"event":"run.stopped".*"at_call":3' "$EVENTS")" "1"
expect "engine runs (3 calls, 3 retries)" "$(grep -c . "$T/engine.log")" "6"
expect "verdict" "$(printf '%s\n' "$OUT" | grep -c 'VERDICT: FAIL')" "1"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$EVENTS" >/dev/null 2>&1 && echo yes || echo no)" "yes"

echo "H5 lock: a live run holds the app, from another folder"
LOCK="$T/machine.lock"; mkdir -p "$LOCK"; echo "$$ $T/other-run" > "$LOCK/pid"
RIFT_SMOKE_LOCK_DIR="$LOCK" run_smoke ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "3"
expect "refusal names the holder and its folder" "$(printf '%s\n' "$OUT" | grep -c "another smoke run is active on this machine (pid $$, folder $T/other-run)")" "1"
expect "no call made" "$(grep -c . "$T/engine.log")" "0"
rm -rf "$LOCK"

echo "H6 archive: an older run's evidence is moved aside first (finding F5)"
rm -rf "$RUN" "$ARCHIVE"; mkdir -p "$RUN"
printf '=== Wazi quota smoke summary ===\nprevious run\n' > "$RUN/summary.txt"
printf 'old\n' > "$RUN/call_1.out"; printf 'old\n' > "$RUN/call_1.err"
printf '{"ts":1,"event":"run.begin","calls":1}\n' > "$RUN/events.jsonl"
run_smoke ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "0"
expect "archived line printed" "$(printf '%s\n' "$OUT" | grep -c 'archived the previous run')" "1"
expect "old summary kept in the archive" "$(cat "$ARCHIVE"/*-previous/summary.txt | grep -c 'previous run')" "1"
expect "old call files kept in the archive" "$(ls "$ARCHIVE"/*-previous/ | grep -c '^call_1\.\(out\|err\)$')" "2"
expect "old events kept in the archive" "$(grep -c '"calls":1' "$ARCHIVE"/*-previous/events.jsonl)" "1"
expect "new summary is not the old one" "$(grep -c 'previous run' "$RUN/summary.txt")" "0"
expect "new events hold only this run" "$(grep -c '"calls":1,' "$EVENTS")" "0"
expect "one archive folder" "$(ls "$ARCHIVE" | wc -l)" "1"

echo "H7 events blocked: the run cannot write its event log, so it is not PASS"
rm -rf "$RUN" "$ARCHIVE"; mkdir -p "$RUN/events.jsonl"
run_smoke ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "1"
expect "every call still answered" "$(summary_value calls_answered)" "5/5"
expect "summary says the events are incomplete" "$(summary_value events_complete | cut -c1-2)" "no"
expect "verdict is FAIL and says why" "$(printf '%s\n' "$OUT" | grep -c 'VERDICT: FAIL — every call answered, but the event log')" "1"
rmdir "$RUN/events.jsonl"

echo "H8 a second heal for the same call (GitHub run 53129260847)"
# call 1 walls; heal 1 verifies; the retry walls again; heal 2 verifies; the retry answers;
# calls 2-5 answer. Verdicts in order: call, probe, call, probe, call, 4 calls.
run_smoke wall ok wall ok ok ok ok ok ok; rc=$RC
expect "exit" "$rc" "0"
expect "calls_healed_after_rotation" "$(summary_value calls_healed_after_rotation)" "1"
expect "one call.retry with reason heal" "$(grep -c '"event":"call.retry","seq":1,"reason":"heal"' "$EVENTS")" "1"
expect "two heals for call 1" "$(grep -c '"event":"heal.begin"' "$EVENTS")" "2"
expect "events validate" "$(python3 -I "$ROOT/scripts/events_evidence.py" "$EVENTS" >/dev/null 2>&1 && echo yes || echo no)" "yes"

echo "H9 the heal budget: a call is failed after two heals, then the stop rule ends the run"
WAZI_SMOKE_HEAL_TRIES=2 run_smoke wall wall wall wall wall wall wall wall wall wall wall wall wall wall wall wall wall wall; rc=$RC
expect "exit" "$rc" "1"
expect "calls_failed" "$(summary_value calls_failed)" "3"
expect "two heals per failed call" "$(grep -c '"event":"heal.begin"' "$EVENTS")" "6"
expect "stopped_early" "$(printf '%s\n' "$OUT" | grep -c '^stopped_early: yes')" "1"

echo "=== $PASS expectations hold, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
