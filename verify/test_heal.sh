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

# --- the fake machine ---------------------------------------------------------
mkdir -p "$T/home/.local/bin" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64" \
         "$T/home/.config/ai.wazicode.desktop/egress" "$T/home/.local/state/opencode" \
         "$T/wazi/app/wazicode-linux-x64/resources" "$T/run"
install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/home/.local/bin/opencode"
install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli"
install -m 0755 "$ROOT/verify/fake_app.sh" "$T/wazi/app/wazicode-linux-x64/ai.wazicode"
install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"
cat > "$T/home/.config/ai.wazicode.desktop/egress/egress.json" <<'JSON'
{"routing": true, "autoRotate": true, "gatewayPort": 48124, "rotations": [], "history": [], "buckets": {}}
JSON
python3 -m http.server "$FAKE_PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
HTTP_PID=$!
sleep 1

run_env() {  # run_env <script> <events-file> <verdicts...>
  local script="$1" events="$2"; shift 2
  printf '%s\n' "$@" > "$T/verdicts"; : > "$T/engine.log"; : > "$events"
  [ -e "$T/rotate-now" ] && [ "${KEEP_ROTATE_TRIGGER:-0}" -ne 1 ] && rm -f "$T/rotate-now"
  cat > "$T/home/.config/ai.wazicode.desktop/egress/egress.json" <<'JSON'
{"routing": true, "autoRotate": true, "gatewayPort": 48124, "rotations": [], "history": [], "buckets": {}}
JSON
  env -i PATH="$PATH" HOME="$T/home" WAZI_HOME="$T/wazi" WAZI_DISPLAY="$XVFB_DISPLAY" WAZI_APP_LOG="$T/app.log" \
      RIFT_EVENTS_FILE="$events" RIFT_RUN_DIR="$T/run" \
      FAKE_VERDICTS="$T/verdicts" FAKE_LOG="$T/engine.log" FAKE_SERVICE_URL="http://127.0.0.1:$FAKE_PORT" \
      FAKE_EGRESS_JSON="$T/home/.config/ai.wazicode.desktop/egress/egress.json" \
      FAKE_ROTATE_TRIGGER="$T/rotate-now" \
      WAZI_ROTATION_WAIT_S="${WAZI_ROTATION_WAIT_S:-4}" WAZI_HEAL_PROBE_SETTLE_S="${WAZI_HEAL_PROBE_SETTLE_S:-0}" \
      WAZI_GATEWAY_WAIT_S="${WAZI_GATEWAY_WAIT_S:-0}" WAZI_SERVICE_WAIT_S=20 ${WAZI_HEAL_PROBE_TRIES:+WAZI_HEAL_PROBE_TRIES="$WAZI_HEAL_PROBE_TRIES"} \
      WAZI_APP_PATTERN='ai\.wazicode-fake' \
      bash "$script" "${HEAL_ARGS:-heal}" > "$T/stdout" 2> "$T/stderr"
  local rc=$?
  if [ "$VERBOSE" -eq 1 ]; then
    echo "    --- $(basename "$script") exit $rc ---"; sed 's/^/    out: /' "$T/stdout" | head -12; sed 's/^/    err: /' "$T/stderr" | head -8
  fi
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

PASS=0; FAIL=0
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

# S5: the exit itself is burned after the rotation: a wall verdict is final, no retry.
run_env "$UPSTREAM" "$T/up.jsonl" wall; up_rc=$?; cp "$T/stdout" "$T/up.out"
run_env "$OURS" "$T/ours.jsonl" wall; ours_rc=$?
echo "S5 wall after the rotation (no retry can help)"
expect "exit (ours)" "$ours_rc" "1"
expect "exit (upstream)" "$up_rc" "1"
expect "stdout byte-identical to upstream" "$(cmp -s "$T/stdout" "$T/up.out" && echo yes || echo no)" "yes"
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

# S8: events never leak a gateway URL or password.
echo "S8 events carry no credential"
run_env "$OURS" "$T/ours.jsonl" other ok >/dev/null 2>&1
expect "no proxyUrl in events" "$(grep -c 'proxyUrl\|wazi:wazi@' "$T/ours.jsonl")" "0"

echo "=== $PASS expectations hold, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
