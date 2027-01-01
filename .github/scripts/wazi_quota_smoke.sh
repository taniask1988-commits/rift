#!/usr/bin/env bash
set -uo pipefail
# End-to-end quota proof against the RUNNING WAZI CODE APP (not a detached
# CLI): every call attaches to the app's background service, so the app's
# egress gateway carries the engine traffic behind its verified WARP exit.
#
#   1. Hammer WAZI_SMOKE_CALLS one-shot runs (fresh session each).
#   2. Whenever a call hits the anonymous free-tier per-IP window ("Free
#      usage limit reached" / provider.free-limit), let the app heal itself
#      (its watchdog rotates to a fresh verified exit; we wait for that
#      rotation and bounce the app so the engine re-binds) and retry.
#   3. PASS only when every call eventually answered with its marker and no
#      call failed permanently. Evidence (rotation count, exit IPs) is read
#      from the app's own egress state.
#
# This is the exact workload shape the factory produces (a task that spawns
# many sub-agent turns), so a PASS here is the proof the factory can run for
# hours without the quota ever stopping it.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# RIFT (phase 1): one pattern table for the wall, and structured events.
# shellcheck source=rift_patterns.sh
[ -f "$SCRIPT_DIR/rift_patterns.sh" ] && . "$SCRIPT_DIR/rift_patterns.sh"
# shellcheck source=rift_events.sh
[ -f "$SCRIPT_DIR/rift_events.sh" ] && . "$SCRIPT_DIR/rift_events.sh"

BASE_DIR="${RIFT_RUN_DIR:-/tmp/wazi-smoke}"
RIFT_ARCHIVE_ROOT="${RIFT_ARCHIVE_ROOT:-/tmp/rift-runs}"
# RIFT (phase 1): one run at a time per app, whichever folder it writes to, and
# no stale evidence from an earlier run. The lock is a directory, which mkdir
# creates atomically; it is keyed by user, not by run folder, because two runs
# in two folders would still drive the one app (review round 1, F12). The
# previous contents are archived under RIFT_ARCHIVE_ROOT, never deleted.
LOCK_DIR="${RIFT_SMOKE_LOCK_DIR:-${XDG_RUNTIME_DIR:-/tmp}/rift-smoke-$(id -u).lock}"
if ! mkdir "$BASE_DIR" 2>/dev/null; then :; fi
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  if [ -f "$LOCK_DIR/pid" ] && kill -0 "$(cut -d' ' -f1 "$LOCK_DIR/pid" 2>/dev/null)" 2>/dev/null; then
    echo "::error:: another smoke run is active on this machine (pid $(cut -d' ' -f1 "$LOCK_DIR/pid"), folder $(cut -d' ' -f2- "$LOCK_DIR/pid")); two runs would drive one app." >&2
    exit 3
  fi
  echo "::warning:: removing a stale lock $LOCK_DIR (no live process)." >&2
  rm -rf "$LOCK_DIR"; mkdir "$LOCK_DIR" || { echo "::error:: cannot lock $LOCK_DIR" >&2; exit 3; }
fi
echo "$$ $BASE_DIR" > "$LOCK_DIR/pid"
trap 'rm -rf "$LOCK_DIR"' EXIT
if ls "$BASE_DIR"/summary.txt "$BASE_DIR"/call_*.out >/dev/null 2>&1; then
  ARCHIVE="$RIFT_ARCHIVE_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-previous"
  mkdir -p "$ARCHIVE"
  for f in "$BASE_DIR"/summary.txt "$BASE_DIR"/call_*.out "$BASE_DIR"/call_*.err "$BASE_DIR"/events.jsonl; do
    [ -e "$f" ] && mv "$f" "$ARCHIVE/" 2>/dev/null
  done
  echo "archived the previous run's evidence to $ARCHIVE"
fi
RIFT_EVENTS_FILE="$BASE_DIR/events.jsonl"
export RIFT_EVENTS_FILE

WAZI_SMOKE_CALLS="${WAZI_SMOKE_CALLS:-25}"
WAZI_SMOKE_MODEL="${WAZI_SMOKE_MODEL:-opencode/deepseek-v4.1-flash-free#high}"
CALL_TIMEOUT="${WAZI_SMOKE_CALL_TIMEOUT:-180}"
# RIFT (phase 1): a call that fails for a non-quota reason right after a
# rotation is retried once after a settle; and the run stops after this many
# failures in a row instead of grinding on for hours (phase-0 findings F2, F6).
WAZI_SMOKE_TRANSIENT_RETRY_S="${WAZI_SMOKE_TRANSIENT_RETRY_S:-5}"
WAZI_SMOKE_MAX_FAILS="${WAZI_SMOKE_MAX_FAILS:-3}"
# RIFT (GitHub run 53129260847): a call gets up to WAZI_SMOKE_HEAL_TRIES heals before
# it is failed. A heal that ends on walled exits means the pool was burned at that
# moment; in that run the next heal, minutes later, found a fresh exit.
WAZI_SMOKE_HEAL_TRIES="${WAZI_SMOKE_HEAL_TRIES:-2}"

EGRESS_JSON="$HOME/.config/ai.wazicode.desktop/egress/egress.json"

if [ -x "$HOME/.local/bin/opencode" ]; then
  OC_BIN="$HOME/.local/bin/opencode"
elif command -v opencode >/dev/null 2>&1; then
  OC_BIN="$(command -v opencode)"
else
  OC_BIN="$HOME/.local/bin/opencode"
fi

egress_rotations() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    print(len(state.get("rotations") or []))
except Exception:
    print(-1)
' "$EGRESS_JSON" 2>/dev/null || echo -1
}

egress_exits() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    seen = []
    for item in state.get("history") or []:
        ip = item.get("ip")
        if ip and ip not in seen:
            seen.append(ip)
    active = (state.get("active") or {}).get("ip")
    if active and active not in seen:
        seen.append(active)
    print(" ".join(seen) if seen else "direct")
except Exception:
    print("unknown")
' "$EGRESS_JSON" 2>/dev/null || echo unknown
}

# 0 = ok, 2 = free-limit, 3 = other failure.
call_once() {
  local seq="$1" attempt="$2"
  local out="$BASE_DIR/call_${seq}.out"
  local err="$BASE_DIR/call_${seq}.err"
  local t0; t0="$(date +%s%3N)"
  timeout --signal=TERM --kill-after=30s "${CALL_TIMEOUT}s" \
    "$OC_BIN" run --auto --archived --model "$WAZI_SMOKE_MODEL" \
    "Reply with exactly SMOKE-${seq} and nothing else." \
    </dev/null >"$out" 2>"$err"
  local rc=$?
  local verdict=3
  if grep -q "SMOKE-${seq}" "$out" 2>/dev/null && ! rift_is_wall "$out"; then
    verdict=0
  elif rift_is_wall - <<< "$(cat "$out" "$err" 2>/dev/null)"; then
    verdict=2
  fi
  rift_emit call "seq=$seq" "attempt=$attempt" "verdict=$([ "$verdict" -eq 0 ] && echo ok || ([ "$verdict" -eq 2 ] && echo wall || echo other))" "rc=$rc" "seconds=$(rift_ms_diff_s "$t0" "$(date +%s%3N)")" "rotations=$(egress_rotations)"
  return "$verdict"
}

# One smoke call: ok on the first answer, the wall on a quota verdict, and one
# retry of a non-quota failure (the engine can still be settling after a
# rotation); the second such failure is final for this call.
call_llm() {
  local seq="$1" verdict=0
  call_once "$seq" 1 || verdict=$?
  if [ "$verdict" -eq 3 ]; then
    printf 'call %3d: no answer for a non-quota reason; retrying once in %ss\n' "$seq" "$WAZI_SMOKE_TRANSIENT_RETRY_S"
    rift_emit call.retry "seq=$seq" "reason=other" "settle_s=$WAZI_SMOKE_TRANSIENT_RETRY_S"
    sleep "$WAZI_SMOKE_TRANSIENT_RETRY_S"
    verdict=0; call_once "$seq" 2 || verdict=$?
    if [ "$verdict" -eq 3 ]; then
      echo "call_${seq} exited without its marker twice:" >&2
      tail -3 "$BASE_DIR/call_${seq}.out" "$BASE_DIR/call_${seq}.err" 2>/dev/null | sed 's/^/  | /' >&2
    fi
  fi
  return "$verdict"
}

heal_via_app() {
  bash "$SCRIPT_DIR/start_wazi_app.sh" heal 2>&1
}

egress_transport() { python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print((json.load(handle).get("active") or {}).get("transport") or "direct")
except Exception:
    print("-")
' "$EGRESS_JSON" 2>/dev/null || echo "-"; }
egress_exit_ip() { python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print((json.load(handle).get("active") or {}).get("ip") or "-")
except Exception:
    print("-")
' "$EGRESS_JSON" 2>/dev/null || echo "-"; }

echo "=== Wazi quota smoke: ${WAZI_SMOKE_CALLS} attached calls on ${WAZI_SMOKE_MODEL} ==="
ROTS_START="$(egress_rotations)"
OK=0; HEALED=0; FAILED=0
CONSEC_FAILS=0
STOPPED_REASON=""
START_TS="$(date +%s)"
rift_emit_egress run.begin "calls=$WAZI_SMOKE_CALLS" "model=$WAZI_SMOKE_MODEL"

seq=1
while [ "$seq" -le "$WAZI_SMOKE_CALLS" ]; do
  verdict=0; call_llm "$seq" || verdict=$?
  if [ "$verdict" -eq 0 ]; then
    OK=$((OK+1))
    printf 'call %3d/%d: ok\n' "$seq" "$WAZI_SMOKE_CALLS"
    seq=$((seq+1))
    continue
  fi
  if [ "$verdict" -eq 2 ]; then
    printf 'call %3d/%d: free-tier window hit — app self-heal engaged\n' "$seq" "$WAZI_SMOKE_CALLS"
    rift_emit_egress wall.hit "seq=$seq"
    heal_try=1
    while [ "$heal_try" -le "$WAZI_SMOKE_HEAL_TRIES" ]; do
      if heal_via_app; then
        # Retry the SAME call after the heal (fresh exit re-bound).
        verdict=0; call_llm "$seq" || verdict=$?
        if [ "$verdict" -eq 0 ]; then
          HEALED=$((HEALED+1))
          printf 'call %3d/%d: healed (fresh exit)\n' "$seq" "$WAZI_SMOKE_CALLS"
          seq=$((seq+1))
          continue 2
        fi
        [ "$verdict" -eq 2 ] || break
      fi
      heal_try=$((heal_try+1))
      if [ "$heal_try" -le "$WAZI_SMOKE_HEAL_TRIES" ]; then
        printf 'call %3d/%d: heal %d did not recover a working exit; healing again\n' "$seq" "$WAZI_SMOKE_CALLS" "$((heal_try-1))"
        rift_emit call.retry "seq=$seq" "reason=heal" "settle_s=0"
      fi
    done
  fi
  FAILED=$((FAILED+1))
  CONSEC_FAILS=$((CONSEC_FAILS+1))
  printf 'call %3d/%d: FAILED (verdict=%d)\n' "$seq" "$WAZI_SMOKE_CALLS" "$verdict"
  rift_emit call.failed "seq=$seq" "verdict=$verdict" "consecutive_fails=$CONSEC_FAILS"
  seq=$((seq+1))
  if [ "$CONSEC_FAILS" -ge "$WAZI_SMOKE_MAX_FAILS" ]; then
    STOPPED_REASON="${WAZI_SMOKE_MAX_FAILS} failures in a row (WAZI_SMOKE_MAX_FAILS)"
    rift_emit run.stopped "reason=$STOPPED_REASON" "at_call=$((seq-1))"
    break
  fi
done
CONSEC_FAILS=0

ROTS_END="$(egress_rotations)"
ELAPSED=$(( $(date +%s) - START_TS ))
# RIFT (review round 1, F6): a PASS needs its own evidence. The run's last
# line is written first, then the file is read back: a run whose event log did
# not take its first and last line cannot be read back, so it is not PASS.
rift_emit run.summary "ok=$OK" "healed=$HEALED" "failed=$FAILED" "attempted=$((seq-1))" "calls=$WAZI_SMOKE_CALLS" "rotations_start=$ROTS_START" "rotations_end=$ROTS_END" "elapsed_s=$ELAPSED" "stopped=$([ -n "$STOPPED_REASON" ] && echo yes || echo no)"
EVENTS_BEGINS="$(grep -c '"event":"run.begin"' "$RIFT_EVENTS_FILE" 2>/dev/null || true)"
EVENTS_SUMMARIES="$(grep -c '"event":"run.summary"' "$RIFT_EVENTS_FILE" 2>/dev/null || true)"
EVENTS_COMPLETE=no
[ "${EVENTS_BEGINS:-0}" -ge 1 ] && [ "${EVENTS_SUMMARIES:-0}" -ge 1 ] && EVENTS_COMPLETE=yes
{
  echo "=== Wazi quota smoke summary ==="
  echo "calls_ok: ${OK}/${WAZI_SMOKE_CALLS}"
  echo "calls_healed_after_rotation: ${HEALED}"
  echo "calls_failed: ${FAILED}"
  echo "calls_answered: $((OK+HEALED))/${WAZI_SMOKE_CALLS}"
  echo "app_rotations_during_run: ${ROTS_START} -> ${ROTS_END}"
  echo "exit_ips_seen: $(egress_exits)"
  echo "elapsed_s: ${ELAPSED}"
  echo "events_file: $RIFT_EVENTS_FILE"
  echo "events_complete: ${EVENTS_COMPLETE} (${EVENTS_BEGINS:-0} run.begin, ${EVENTS_SUMMARIES:-0} run.summary)"
  if [ -n "$STOPPED_REASON" ]; then
    echo "stopped_early: yes — $STOPPED_REASON; $((seq-1)) of ${WAZI_SMOKE_CALLS} calls attempted"
  else
    echo "stopped_early: no"
  fi
  if [ "$FAILED" -eq 0 ] && [ "$EVENTS_COMPLETE" = yes ]; then
    echo "VERDICT: PASS — every call answered; quota never stopped the workload."
  elif [ "$FAILED" -eq 0 ]; then
    echo "VERDICT: FAIL — every call answered, but the event log at $RIFT_EVENTS_FILE is incomplete, so the run cannot be read back."
  else
    echo "VERDICT: FAIL — ${FAILED} call(s) failed even after app self-healing."
  fi
} | tee "$BASE_DIR/summary.txt"

[ "$FAILED" -eq 0 ] && [ "$EVENTS_COMPLETE" = yes ]
