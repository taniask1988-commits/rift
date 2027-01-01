#!/usr/bin/env bash
set -uo pipefail
# Run the Wazi Code desktop app itself — headless on a CI runner.
#
# The app is not just a UI: it owns the factory's engine runtime.
#   * It stages the patched opencode-cli and runs `serve --service` — the
#     background service every `opencode run` attaches to (service discovery
#     via ~/.local/state/opencode/service.json).
#   * It runs the Wazi egress gateway on loopback (default port 13430) with
#     routing:true + autoRotate:true by default, so the engine's traffic
#     rides behind a probe-verified WARP exit (bundled usque MASQUE).
#   * Its usage-auto-reset watchdog scans the engine log every 2s and
#     rotates to a fresh verified exit whenever "Free usage limit reached"
#     appears (the anonymous free tier limits per-IP; a fresh exit restores
#     the window). A bounce (app restart) re-binds the engine's connections
#     through the new exit.
#
# Modes:
#   start   (default) ensure Xvfb + app + service + egress, then a live
#           FC_OK probe. If the probe hits the free-tier limit: wait for the
#           app's own rotation, bounce, re-probe (up to WAZI_START_PASSES).
#   bounce  stop the app + engine, relaunch, wait until healthy again.
#   heal    wait for a NEW egress rotation (vs the current count), bounce,
#           then verify with a live probe. An exit that answers with the wall
#           was used up before this run landed on it: wait for the next rotation
#           and try again, up to WAZI_HEAL_MAX_EXITS exits. Exit 0 only when a
#           probe passes.
#   status  print app/service/egress state.
#
# Env: WAZI_HOME (default ~/wazi), WAZI_DISPLAY (:99), WAZI_START_PASSES (3),
#      WAZI_ROTATION_WAIT_S (600), WAZI_PROBE_MODEL, WAZI_SERVICE_WAIT_S (240),
#      WAZI_HEAL_PROBE_TRIES (3), WAZI_HEAL_PROBE_SETTLE_S (5),
#      WAZI_GATEWAY_WAIT_S (60), WAZI_HEAL_MAX_EXITS (3).

WAZI_HOME="${WAZI_HOME:-$HOME/wazi}"
WAZI_DISPLAY="${WAZI_DISPLAY:-:99}"
WAZI_START_PASSES="${WAZI_START_PASSES:-3}"
# RIFT (phase 1, finding F4): 600 s instead of the template's 240. On GitHub
# run 53124736103 the app's rotation landed 250 s after the wall hit, 11 s after
# the heal had given up and bounced into the burned exit; the call was lost.
WAZI_ROTATION_WAIT_S="${WAZI_ROTATION_WAIT_S:-600}"
WAZI_SERVICE_WAIT_S="${WAZI_SERVICE_WAIT_S:-240}"
WAZI_PROBE_MODEL="${WAZI_PROBE_MODEL:-opencode/deepseek-v4.1-flash-free}"
# RIFT (phase 1): heal retries. After a bounce the engine can refuse the first
# probe while it is still coming up; do_start always retried, do_heal did not.
WAZI_HEAL_PROBE_TRIES="${WAZI_HEAL_PROBE_TRIES:-3}"
WAZI_HEAL_PROBE_SETTLE_S="${WAZI_HEAL_PROBE_SETTLE_S:-5}"
# RIFT (phase 1): after a bounce, wait for the loopback gateway to carry traffic
# before probing; the engine port answers before the gateway has an upstream.
WAZI_GATEWAY_WAIT_S="${WAZI_GATEWAY_WAIT_S:-60}"
# RIFT (phase 1, finding F7): exits to try in one heal. A rotation can land on
# an egress IP that is already at the free-tier wall, because WARP exits are
# shared (GitHub run 53088972289, call 40: first exit walled, next one fine).
WAZI_HEAL_MAX_EXITS="${WAZI_HEAL_MAX_EXITS:-3}"

APP_DIR="$WAZI_HOME/app/wazicode-linux-x64"
APP_BIN="$APP_DIR/ai.wazicode"
APP_CLI="$APP_DIR/resources/opencode-cli"
STAGE_DIR="$HOME/.config/ai.wazicode.desktop/cli/3.0.0-x64"
EGRESS_JSON="$HOME/.config/ai.wazicode.desktop/egress/egress.json"
APP_LOG="${WAZI_APP_LOG:-/tmp/wazi-app.log}"

if [ -x "$HOME/.local/bin/opencode" ]; then
  # The install script hard-gates this binary to the Wazi engine version —
  # prefer it over anything else an image may put on PATH.
  OC_BIN="$HOME/.local/bin/opencode"
elif command -v opencode >/dev/null 2>&1; then
  OC_BIN="$(command -v opencode)"
else
  OC_BIN="$HOME/.local/bin/opencode"
fi

log() { echo "[wazi-app] $*"; }

# RIFT (phase 1): structured events, silent beside the text output.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=rift_events.sh
[ -f "$SCRIPT_DIR/rift_events.sh" ] && . "$SCRIPT_DIR/rift_events.sh"
# RIFT (phase 1): the probe's "is this the wall" comes from the one pattern table.
# shellcheck source=rift_patterns.sh
[ -f "$SCRIPT_DIR/rift_patterns.sh" ] && . "$SCRIPT_DIR/rift_patterns.sh"

# --- state readers -----------------------------------------------------------

# RIFT (phase 1): the app's process pattern, overridable so a test on a fake
# app can never match, stop or count the real one. The default is the
# template's literal pattern.
WAZI_APP_PATTERN="${WAZI_APP_PATTERN:-ai\.wazicode}"

app_running() { pgrep -f "$WAZI_APP_PATTERN" >/dev/null 2>&1; }
xvfb_running() { pgrep -f "Xvfb ${WAZI_DISPLAY}" >/dev/null 2>&1; }

service_url() {
  timeout 15 "$OC_BIN" service status 2>/dev/null | head -1
}

service_alive() {
  local url
  url="$(service_url)"
  [ -n "$url" ] || return 1
  curl -s --max-time 5 -o /dev/null "$url" && return 0 || return 1
}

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

egress_routing_on() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    print("yes" if state.get("routing") else "no")
except Exception:
    print("no")
' "$EGRESS_JSON" 2>/dev/null | grep -qx yes
}

egress_summary() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    active = state.get("active") or {}
    print(
        "routing=%s autoRotate=%s rotations=%d active_transport=%s exit_ip=%s"
        % (
            state.get("routing"),
            state.get("autoRotate"),
            len(state.get("rotations") or []),
            active.get("transport") or "direct",
            active.get("ip") or "-",
        )
    )
except Exception as exc:
    print("egress state unreadable: %s" % exc)
' "$EGRESS_JSON" 2>/dev/null
}

# --- waits -------------------------------------------------------------------

wait_for_service() {
  local waited=0
  while [ "$waited" -lt "$WAZI_SERVICE_WAIT_S" ]; do
    app_running || { sleep 5; waited=$((waited+5)); continue; }
    if service_alive; then rift_emit service.alive "url=$(service_url)" "waited_s=$waited"; return 0; fi
    sleep 5
    waited=$((waited+5))
  done
  log "::error:: background service did not become healthy within ${WAZI_SERVICE_WAIT_S}s"
  return 1
}

wait_for_egress_routing() {
  local waited=0
  while [ "$waited" -lt 60 ]; do
    if egress_routing_on; then rift_emit egress.routing "waited_s=$waited" "transport=$(egress_transport)" "exit_ip=$(egress_exit_ip)"; return 0; fi
    sleep 5
    waited=$((waited+5))
  done
  log "::warning:: egress routing did not report enabled within 60s; the app may still rotate on demand."
  return 0
}

# RIFT (phase 1): the time of the newest rotation in the app's ledger, from the
# cumulative history (falling back to rotations[]). A count cannot decide this:
# rotations[] is a rolling window, so it can shrink while a heal waits and hide
# a rotation that did happen (sandbox run of 2027-01-01 06:09 UTC: 12 -> 1
# while a rotation landed 112 s into the wait).
egress_last_rotation_ms() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    stamps = [item.get("at") for item in (state.get("history") or []) if isinstance(item.get("at"), int)]
    if not stamps:
        stamps = [item for item in (state.get("rotations") or []) if isinstance(item, int)]
    print(max(stamps) if stamps else 0)
except Exception:
    print(0)
' "$EGRESS_JSON" 2>/dev/null || echo 0
}

# wait_for_new_rotation <newest-rotation-ms-at-start>
# Returns 0 when the ledger records a rotation newer than that time. The count
# in the log line and the event is the rolling window's length, for reading
# only. The ledger is read once more after the last sleep, so a rotation that
# lands in the last seconds of the wait is not missed.
wait_for_new_rotation() {
  local baseline_ms="$1" waited=0 current newest
  current="$(egress_rotations)"
  while :; do
    newest="$(egress_last_rotation_ms)"
    if [ "$newest" -gt "$baseline_ms" ] 2>/dev/null; then
      # The caller's baseline becomes this rotation's time, so a rotation that
      # lands while the caller probes this exit still counts as new for the next.
      baseline_ms="$newest"
      log "rotation completed (count ${current} -> $(egress_rotations))."
      rift_emit rotation.observed "from=$current" "to=$(egress_rotations)" "waited_s=$waited" "transport=$(egress_transport)" "exit_ip=$(egress_exit_ip)"
      return 0
    fi
    [ "$waited" -ge "$WAZI_ROTATION_WAIT_S" ] && break
    sleep 5
    waited=$((waited+5))
  done
  log "::warning:: no new egress rotation observed within ${WAZI_ROTATION_WAIT_S}s."
  rift_emit rotation.timeout "waited_s=$waited" "transport=$(egress_transport)" "exit_ip=$(egress_exit_ip)"
  return 1
}

# RIFT (phase 1): how many exits the app's own ledger (egress.json buckets) holds
# as burned and will not reuse yet. Read, never written.
egress_burned_exits() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print(len(json.load(handle).get("buckets") or {}))
except Exception:
    print(0)
' "$EGRESS_JSON" 2>/dev/null || echo 0
}

# RIFT (phase 1): the active exit as event fields (never the gateway URL).
egress_transport() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print((json.load(handle).get("active") or {}).get("transport") or "direct")
except Exception:
    print("-")
' "$EGRESS_JSON" 2>/dev/null || echo "-"
}
egress_exit_ip() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print((json.load(handle).get("active") or {}).get("ip") or "-")
except Exception:
    print("-")
' "$EGRESS_JSON" 2>/dev/null || echo "-"
}

gateway_port() {
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        print(int(json.load(handle).get("gatewayPort") or 13430))
except Exception:
    print(13430)
' "$EGRESS_JSON" 2>/dev/null || echo 13430
}

# RIFT (phase 1): wait until the loopback gateway carries traffic. The engine
# port answers before the gateway has an upstream (phase-0 finding F3), so this
# is the readiness a probe actually needs. Emits gateway.ready or gateway.timeout.
wait_for_gateway() {
  local waited=0 port code=""
  port="$(gateway_port)"
  while [ "$waited" -lt "$WAZI_GATEWAY_WAIT_S" ]; do
    code="$(curl -s -o /dev/null --max-time 8 -w '%{http_code}' -x "http://127.0.0.1:${port}" https://cloudflare.com/cdn-cgi/trace 2>/dev/null)"
    if [ "$code" = "200" ]; then
      rift_emit gateway.ready "port=$port" "waited_s=$waited"
      return 0
    fi
    sleep 2
    waited=$((waited+2))
  done
  rift_emit gateway.timeout "port=$port" "waited_s=$waited" "last_code=${code:-none}"
  return 1
}

# --- launch / bounce ----------------------------------------------------------

ensure_xvfb() {
  xvfb_running && return 0
  if ! command -v Xvfb >/dev/null 2>&1; then
    if command -v sudo >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
      sudo apt-get install -y -qq xvfb >/dev/null 2>&1 || true
    fi
  fi
  command -v Xvfb >/dev/null 2>&1 || {
    log "::error:: Xvfb is required to run the app headlessly and could not be installed."
    return 1
  }
  setsid -f Xvfb "$WAZI_DISPLAY" -screen 0 1280x900x24 >/dev/null 2>&1
  sleep 2
  xvfb_running
}

launch_app() {
  ensure_xvfb || return 1
  # The app stages the bundled CLI itself; stage the PATCHED binary first so
  # the staged copy can never fall back to the unpatched one (runbook gotcha).
  mkdir -p "$STAGE_DIR"
  install -m 0755 "$APP_CLI" "$STAGE_DIR/opencode-cli" 2>/dev/null || true
  DISPLAY="$WAZI_DISPLAY" ELECTRON_DISABLE_SECURITY_WARNINGS=1 \
    setsid -f "$APP_BIN" --no-sandbox --disable-gpu-sandbox >"$APP_LOG" 2>&1
  log "app launched on display ${WAZI_DISPLAY} (log: ${APP_LOG})."
  rift_emit app.launch "display=$WAZI_DISPLAY"
}

stop_app() {
  "$OC_BIN" service stop >/dev/null 2>&1 || true
  pkill -f "$WAZI_APP_PATTERN" >/dev/null 2>&1 || true
  pkill -f "${STAGE_DIR}/opencode-cli serve" >/dev/null 2>&1 || true
  sleep 2
  pkill -f "${STAGE_DIR}/opencode-cli serve" >/dev/null 2>&1 || true
}

bounce() {
  log "bouncing the Wazi app (engine re-binds through the active exit)..."
  local t0; t0="$(date +%s%3N)"
  rift_emit bounce.begin
  stop_app
  launch_app || return 1
  wait_for_service || return 1
  wait_for_egress_routing
  rift_emit bounce.done "seconds=$(rift_ms_diff_s "$t0" "$(date +%s%3N)")"
}

# --- live probe ---------------------------------------------------------------

# 0 = ok, 2 = free-limit, 3 = other failure. $1 = phase label for events (start|heal).
probe_engine() {
  local phase="${1:-start}" out="/tmp/wazi-probe-$$.out" err="/tmp/wazi-probe-$$.err" rc t0 verdict out_bytes
  t0="$(date +%s%3N)"
  timeout 120 "$OC_BIN" run --auto --archived --model "$WAZI_PROBE_MODEL" \
    "Reply with exactly FC_OK and nothing else." \
    </dev/null >"$out" 2>"$err"
  rc=$?
  if grep -q "FC_OK" "$out" 2>/dev/null; then
    rm -f "$out" "$err"; rift_emit probe "phase=$phase" "verdict=ok" "rc=$rc" "seconds=$(rift_ms_diff_s "$t0" "$(date +%s%3N)")"; return 0
  fi
  if { cat "$out" "$err" 2>/dev/null; } | rift_is_wall -; then
    rm -f "$out" "$err"; rift_emit probe "phase=$phase" "verdict=wall" "rc=$rc" "seconds=$(rift_ms_diff_s "$t0" "$(date +%s%3N)")"; return 2
  fi
  verdict=other
  log "probe failed (exit ${rc}); last lines:"
  tail -5 "$out" "$err" 2>/dev/null | sed 's/^/  | /' >&2
  out_bytes="$(wc -c <"$out" 2>/dev/null || echo 0)"
  rm -f "$out" "$err"
  rift_emit probe "phase=$phase" "verdict=$verdict" "rc=$rc" "seconds=$(rift_ms_diff_s "$t0" "$(date +%s%3N)")" "out_bytes=$out_bytes"
  return 3
}

# --- modes --------------------------------------------------------------------

do_start() {
  local t0; t0="$(date +%s%3N)"
  rift_emit start.begin "passes=$WAZI_START_PASSES"
  if app_running && service_alive; then
    log "app already running; verifying egress and engine."
  else
    stop_app
    # RIFT (review round 2, F3): every start ends in its file, also one that fails
    # before any probe; the reason says where it stopped.
    launch_app || { rift_emit_since start.failed "$t0" "passes=$WAZI_START_PASSES" "reason=launch"; return 1; }
    wait_for_service || { rift_emit_since start.failed "$t0" "passes=$WAZI_START_PASSES" "reason=service"; return 1; }
  fi
  wait_for_egress_routing
  wait_for_gateway || true
  local pass=1 verdict
  while [ "$pass" -le "$WAZI_START_PASSES" ]; do
    verdict=0; probe_engine start || verdict=$?
    if [ "$verdict" -eq 0 ]; then
      log "engine probe passed (pass ${pass}); $(egress_summary)"
      rift_emit_since start.ready "$t0" "pass=$pass"
      return 0
    fi
    if [ "$verdict" -eq 2 ]; then
      log "free-tier window exhausted (pass ${pass}); waiting for the app's egress rotation, then bouncing."
      wait_for_new_rotation "$(egress_last_rotation_ms)" || true
    else
      log "engine probe failed (pass ${pass}); bouncing the app before retrying."
    fi
    bounce || { rift_emit_since start.failed "$t0" "passes=$WAZI_START_PASSES" "reason=bounce"; return 1; }
    wait_for_gateway || true
    pass=$((pass+1))
  done
  log "::error:: engine did not answer FC_OK after ${WAZI_START_PASSES} passes; $(egress_summary)"
  rift_emit_since start.failed "$t0" "passes=$WAZI_START_PASSES"
  return 1
}

do_heal() {
  app_running || { log "app is not running; starting it."; do_start; return $?; }
  rift_emit_egress heal.begin
  local t0; t0="${RIFT_LAST_TS:-$(date +%s%3N)}"
  # RIFT (phase 1): try up to WAZI_HEAL_MAX_EXITS exits. Per exit: wait for a
  # new rotation, bounce, wait for the gateway, then probe up to
  # WAZI_HEAL_PROBE_TRIES times (the engine can still be coming up after the
  # bounce, phase-0 finding F1). A probe that answers with the wall means the
  # exit was used up before this run landed on it (WARP exits are shared,
  # finding F7): move on to the next rotation. Without an observed rotation
  # there is no next exit to try, so that heal ends as the template's did.
  # Only the probe decides; the exit IP the app reports can change within one
  # rotation (MASQUE and WireGuard, IPv4 and IPv6), so it is logged, not checked.
  local exit_try=1 probes=0 try baseline_ms rotated verdict=0
  baseline_ms="$(egress_last_rotation_ms)"
  while :; do
    rotated=1
    if ! wait_for_new_rotation "$baseline_ms"; then
      # No rotation observed: force one by bouncing, which re-establishes the
      # engine behind the current (possibly fresh) exit.
      log "no rotation observed; bouncing anyway to re-bind the engine."
      rotated=0
    fi
    # RIFT (review round 2, F3): a heal that fails inside its bounce still ends
    # in the event log, with the bounce named as the reason and no verdict.
    if ! bounce; then
      rift_emit_since heal.failed "$t0" "probes=$probes" "exits=$exit_try" "verdict=0" "reason=bounce" "burned_exits=$(egress_burned_exits)"
      return 1
    fi
    wait_for_gateway || true
    try=1
    while :; do
      verdict=0; probe_engine heal "$try" || verdict=$?
      probes=$((probes+1))
      if [ "$verdict" -eq 0 ]; then
        log "heal verified; $(egress_summary)"
        rift_emit_since heal.verified "$t0" "probes=$probes" "exits=$exit_try"
        return 0
      fi
      if [ "$verdict" -ne 3 ] || [ "$try" -ge "$WAZI_HEAL_PROBE_TRIES" ]; then
        break
      fi
      log "probe not answered after the bounce (try ${try}/${WAZI_HEAL_PROBE_TRIES}, verdict=${verdict}); retrying in ${WAZI_HEAL_PROBE_SETTLE_S}s."
      sleep "$WAZI_HEAL_PROBE_SETTLE_S"
      try=$((try+1))
    done
    if [ "$verdict" -eq 2 ] && [ "$rotated" -eq 1 ] && [ "$exit_try" -lt "$WAZI_HEAL_MAX_EXITS" ]; then
      log "exit ${exit_try} of ${WAZI_HEAL_MAX_EXITS} is already at the free-tier wall; waiting for the next rotation."
      rift_emit_egress heal.exhausted "exits=$exit_try" "max_exits=$WAZI_HEAL_MAX_EXITS" "probes=$probes"
      exit_try=$((exit_try+1))
      continue
    fi
    break
  done
  # The count of burned exits says whether a next exit could ever have come.
  local burned; burned="$(egress_burned_exits)"
  log "::warning:: heal completed but the probe did not pass (verdict=${verdict}); $(egress_summary); burned_exits=${burned}"
  rift_emit_since heal.failed "$t0" "probes=$probes" "exits=$exit_try" "verdict=$verdict" "burned_exits=$burned"
  return 1
}

do_status() {
  echo "app_process: $(app_running && echo running || echo stopped)"
  echo "xvfb_${WAZI_DISPLAY}: $(xvfb_running && echo running || echo stopped)"
  echo "service_url: $(service_url || echo unavailable)"
  echo "service_alive: $(service_alive && echo yes || echo no)"
  echo "egress: $(egress_summary)"
  exit 0
}

MODE="${1:-start}"
case "$MODE" in
  start)  do_start ;;
  bounce) bounce ;;
  heal)   do_heal ;;
  status) do_status ;;
  *) echo "usage: start_wazi_app.sh [start|bounce|heal|status]" >&2; exit 2 ;;
esac
