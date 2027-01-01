#!/usr/bin/env bash
# rift doctor — is the quota engine healthy on this machine, and if not, what
# exactly is wrong? One line per check, a non-zero exit when any check fails,
# and a repair for the one fault that is safe to repair without the app.
#
# The reference for the shape is `flutter doctor` (flutter/flutter,
# packages/flutter_tools/lib/src/doctor.dart): each component gets a line,
# a tick or a cross, the detail beside it, and a fix under a cross.
#
# Checks (each reads state the runtime already writes; nothing is guessed):
#   Xvfb          a display for the headless app
#   engine        the opencode binary on PATH is the Wazi engine, v3.0.0
#   patch         no Windows build path is left in the installed or staged CLI
#   staged copy   ~/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli is
#                 byte-identical to the patched resources/opencode-cli
#   shims         the POSIX shims the patched CLI resolves against exist
#   app           the Wazi app process is running
#   service       the engine's background service answers HTTP
#   egress        egress.json is readable and routing is on
#   gateway       the loopback egress gateway carries traffic (phase-0 F3)
#   probe         a live FC_OK probe through the app's service
#
# Usage:
#   rift_doctor.sh [--no-probe] [--only a,b,c] [--json] [--repair]
# Exit: 0 every check passed or was skipped; 1 at least one failed; 2 usage.
# --repair re-stages the staged copy (and re-installs the PATH binary) from
# the patched CLI when they differ, then re-checks. It starts nothing.
#
# Limits, in the doctor's own words: it makes one probe call and reports what
# that one call answered; it looks no further than the loopback gateway, so it
# cannot say whether the provider beyond it is healthy; it repairs one fault
# (a stale staged copy) and leaves every other fault on the screen with its fix.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# RIFT (review round 2, F7): the doctor's own lines go to their own file, never
# into the evidence of the last smoke run, unless a file is named explicitly.
RIFT_EVENTS_FILE="${RIFT_EVENTS_FILE:-${RIFT_RUN_DIR:-/tmp/wazi-smoke}/doctor.jsonl}"
# shellcheck source=rift_events.sh
[ -f "$SCRIPT_DIR/rift_events.sh" ] && . "$SCRIPT_DIR/rift_events.sh"
# shellcheck source=rift_patterns.sh
[ -f "$SCRIPT_DIR/rift_patterns.sh" ] && . "$SCRIPT_DIR/rift_patterns.sh"

WAZI_VERSION="3.0.0"
WAZI_HOME="${WAZI_HOME:-$HOME/wazi}"
WAZI_DISPLAY="${WAZI_DISPLAY:-:99}"
APP_DIR="$WAZI_HOME/app/wazicode-linux-x64"
APP_CLI="$APP_DIR/resources/opencode-cli"
STAGE_DIR="$HOME/.config/ai.wazicode.desktop/cli/3.0.0-x64"
EGRESS_JSON="$HOME/.config/ai.wazicode.desktop/egress/egress.json"
SERVICE_JSON="$HOME/.local/state/opencode/service.json"
OC_BIN="${OC_BIN:-$HOME/.local/bin/opencode}"

# Every check by name, as --only accepts it: lower case, a space or a hyphen
# between words, on both sides (review round 2, F2: "--only Xvfb" selected nothing).
ALL_CHECKS="xvfb engine patch staged-copy shims app service egress gateway probe"
rift_norm() { printf '%s' "$1" | tr 'A-Z ' 'a-z-'; }
usage_error() {  # usage_error <message>; exit 2
  echo "rift_doctor: $1" >&2
  echo "usage: rift_doctor.sh [--no-probe] [--only a,b,c] [--json] [--repair]" >&2
  echo "       --only accepts: $(echo "$ALL_CHECKS" | tr ' ' ',')" >&2
  exit 2
}
DO_PROBE=1; DO_REPAIR=0; AS_JSON=0; ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --no-probe) DO_PROBE=0 ;;
    --repair) DO_REPAIR=1 ;;
    --json) AS_JSON=1 ;;
    --only) shift; [ $# -gt 0 ] || usage_error "--only needs a list of checks"; ONLY="$1" ;;
    -h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) usage_error "unknown option: $1" ;;
  esac
  shift
done

if [ -n "$ONLY" ]; then
  IFS=',' read -r -a _wanted <<< "$ONLY"
  _normalised=""
  for w in "${_wanted[@]}"; do
    name="$(rift_norm "$w")"
    case " $ALL_CHECKS " in *" $name "*) ;; *) usage_error "--only: no check named '$w'" ;; esac
    _normalised="${_normalised:+$_normalised,}$name"
  done
  ONLY="$_normalised"
fi

RESULTS=()   # "name|status|detail|fix"
FAILED=0
WANTED() { [ -z "$ONLY" ] || case ",$ONLY," in *",$(rift_norm "$1"),"*) return 0 ;; *) return 1 ;; esac; }

record() {  # record <name> <ok|fail|skip> <detail> [fix]
  RESULTS+=("$1|$2|$3|${4:-}")
  rift_emit doctor.check "check=$1" "status=$2" "detail=$3" "repair=$DO_REPAIR"
  [ "$2" = "fail" ] && FAILED=$((FAILED+1))
  return 0
}

sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
count_win_paths() { python3 -c '
import sys
try:
    print(open(sys.argv[1], "rb").read().count(b"focuscode-main"))
except OSError:
    print(-1)
' "$1" 2>/dev/null || echo -1; }

# --- checks -------------------------------------------------------------------

check_xvfb() {
  WANTED xvfb || return 0
  if pgrep -f "Xvfb ${WAZI_DISPLAY}" >/dev/null 2>&1; then
    record "Xvfb" ok "running on ${WAZI_DISPLAY}"
  elif command -v Xvfb >/dev/null 2>&1; then
    record "Xvfb" ok "installed; not running on ${WAZI_DISPLAY} (start_wazi_app.sh starts it)"
  else
    record "Xvfb" fail "not installed" "install the xvfb package; the app needs a display"
  fi
}

check_engine() {
  WANTED engine || return 0
  local v; v="$(timeout 20 "$OC_BIN" --version 2>/dev/null)"
  if [ -x "$OC_BIN" ] && printf '%s' "$v" | grep -q "v${WAZI_VERSION}"; then
    record "engine" ok "$v at $OC_BIN"
  elif [ ! -x "$OC_BIN" ]; then
    record "engine" fail "no opencode at $OC_BIN" "run install_wazi_cli.sh"
  else
    record "engine" fail "version is '${v:-unknown}', expected v${WAZI_VERSION}" "run install_wazi_cli.sh (it re-pins the release)"
  fi
}

check_patch() {
  WANTED patch || return 0
  local n
  n="$(count_win_paths "$APP_CLI")"
  if [ "$n" = "0" ]; then
    record "patch" ok "no Windows build path in $APP_CLI"
  elif [ "$n" = "-1" ]; then
    record "patch" fail "$APP_CLI is missing" "run install_wazi_cli.sh"
  else
    record "patch" fail "$n Windows build path(s) left in $APP_CLI" "run install_wazi_cli.sh; it re-applies wazi_patch_cli.py"
  fi
}

check_staged() {
  WANTED "staged copy" || return 0
  local staged="$STAGE_DIR/opencode-cli" a b n
  if [ ! -f "$staged" ]; then
    record "staged copy" fail "missing: $staged" "run start_wazi_app.sh (it stages the patched CLI before launching) or rift_doctor.sh --repair"
    return 0
  fi
  n="$(count_win_paths "$staged")"
  if [ "$n" != "0" ]; then
    record "staged copy" fail "$staged holds $n Windows build path(s): an unpatched copy is staged" "rift_doctor.sh --repair re-stages the patched CLI"
    return 0
  fi
  a="$(sha "$staged")"; b="$(sha "$APP_CLI")"
  if [ -n "$a" ] && [ "$a" = "$b" ]; then
    record "staged copy" ok "sha256 ${a:0:12}… matches the patched CLI"
  else
    record "staged copy" fail "sha256 ${a:0:12}… differs from the patched CLI ${b:0:12}…" "rift_doctor.sh --repair re-stages the patched CLI"
  fi
}

repair_staged() {
  [ -f "$APP_CLI" ] || { echo "repair: cannot re-stage, $APP_CLI is missing" >&2; return 1; }
  mkdir -p "$STAGE_DIR" && install -m 0755 "$APP_CLI" "$STAGE_DIR/opencode-cli" && \
    { [ -x "$OC_BIN" ] && [ "$(sha "$OC_BIN")" = "$(sha "$APP_CLI")" ] || install -m 0755 "$APP_CLI" "$OC_BIN"; }
  rift_emit doctor.repair "what=staged-copy" "from=$APP_CLI"
}

check_shims() {
  WANTED shims || return 0
  local base="$WAZI_HOME/shim" missing=0
  for d in npmcli/run-script/lib npmcli/arborist/lib wfa effect/platform-node photon-node; do
    [ -d "$base/$d" ] || missing=$((missing+1))
  done
  [ -f "$base/photon-node/photon_rs_bg.wasm" ] || missing=$((missing+1))
  if [ "$missing" -eq 0 ]; then
    record "shims" ok "5 shimmed engine paths and the WASM shim are present under $base"
  else
    record "shims" fail "$missing shim path(s) missing under $base" "run install_wazi_cli.sh"
  fi
}

check_app() {
  WANTED app || return 0
  if pgrep -f "ai\.wazicode" >/dev/null 2>&1; then
    record "app" ok "running ($(pgrep -f 'ai\.wazicode' | wc -l) process(es))"
  else
    record "app" fail "not running" "bash .github/scripts/start_wazi_app.sh start"
  fi
}

check_service() {
  WANTED service || return 0
  local url
  url="$(timeout 15 "$OC_BIN" service status 2>/dev/null | head -1)"
  if [ -n "$url" ] && curl -s --max-time 5 -o /dev/null "$url"; then
    record "service" ok "answering at $url"
  elif [ -f "$SERVICE_JSON" ]; then
    record "service" fail "service.json exists but $url does not answer" "bash .github/scripts/start_wazi_app.sh bounce"
  else
    record "service" skip "no service yet (the app starts it)"
  fi
}

check_egress() {
  WANTED egress || return 0
  local detail
  detail="$(python3 -c '
import json, sys
try:
    s = json.load(open(sys.argv[1]))
except OSError:
    sys.exit(1)
a = s.get("active") or {}; b = s.get("buckets") or {}
print("routing=%s autoRotate=%s burned_exits=%d; transport=%s exit_ip=%s" % (
    "on" if s.get("routing") else "off", "on" if s.get("autoRotate") else "off",
    sum(1 for x in b.values() if x.get("reason") == "quota"),
    a.get("transport") or "direct", a.get("ip") or "-"))
' "$EGRESS_JSON" 2>/dev/null)"
  if [ -z "$detail" ]; then
    record "egress" fail "egress.json unreadable at $EGRESS_JSON" "start the app once; it writes the file"
  elif printf '%s' "$detail" | grep -q "routing=on"; then
    record "egress" ok "$detail"
  else
    record "egress" fail "$detail" "routing is off; bash .github/scripts/start_wazi_app.sh bounce re-reads the app defaults"
  fi
}

check_gateway() {
  WANTED gateway || return 0
  pgrep -f "ai\.wazicode" >/dev/null 2>&1 || { record "gateway" skip "app not running"; return 0; }
  local port code
  port="$(python3 -c 'import json,sys; print(int(json.load(open(sys.argv[1])).get("gatewayPort") or 13430))' "$EGRESS_JSON" 2>/dev/null || echo 13430)"
  code="$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' -x "http://127.0.0.1:${port}" https://cloudflare.com/cdn-cgi/trace 2>/dev/null)"
  if [ "$code" = "200" ]; then
    record "gateway" ok "carries traffic on 127.0.0.1:${port}"
  else
    record "gateway" fail "no upstream: HTTP ${code:-000} through 127.0.0.1:${port}" "the app has no healthy exit; wait for its rotation or bash $SCRIPT_DIR/start_wazi_app.sh heal"
  fi
}

check_probe() {
  WANTED probe || return 0
  [ "$DO_PROBE" -eq 1 ] || { record "probe" skip "--no-probe"; return 0; }
  pgrep -f "ai\.wazicode" >/dev/null 2>&1 || { record "probe" skip "app not running"; return 0; }
  local out err rc t0 secs
  out="$(mktemp)"; err="$(mktemp)"
  t0="$(date +%s%3N)"
  timeout 120 "$OC_BIN" run --auto --archived --model "${WAZI_PROBE_MODEL:-opencode/deepseek-v4.1-flash-free}" \
    "Reply with exactly FC_OK and nothing else." </dev/null >"$out" 2>"$err"
  rc=$?
  secs="$(rift_ms_diff_s "$t0" "$(date +%s%3N)")"
  if grep -q "FC_OK" "$out" 2>/dev/null; then
    record "probe" ok "answered FC_OK in ${secs}s"
  elif { cat "$out" "$err"; } | rift_is_wall -; then
    record "probe" fail "free-tier window exhausted on the current exit (${secs}s)" \
      "bash $SCRIPT_DIR/start_wazi_app.sh heal  (waits for a fresh exit, bounces the app, probes again; the egress line says how many exits the app holds as burned)"
  else
    record "probe" fail "no answer in ${secs}s (exit ${rc})" \
      "bash $SCRIPT_DIR/start_wazi_app.sh bounce, then run the doctor again"
  fi
  rm -f "$out" "$err"
}

# --- run ----------------------------------------------------------------------

rift_emit doctor.begin "repair=$DO_REPAIR" "probe=$DO_PROBE"
check_xvfb; check_engine; check_patch; check_staged; check_shims; check_app; check_service; check_egress; check_gateway; check_probe

if [ "$DO_REPAIR" -eq 1 ]; then
  # Re-stage, then re-run the checks that a re-stage can change.
  if repair_staged; then
    # Replace the rows a re-stage can change; every other row, and its failure, stays.
    kept=(); row=""
    for row in "${RESULTS[@]}"; do
      case "${row%%|*}" in patch|"staged copy"|engine) ;; *) kept+=("$row") ;; esac
    done
    RESULTS=("${kept[@]}")
    check_patch; check_staged; check_engine
    FAILED=0
    for row in "${RESULTS[@]}"; do
      case "$row" in *"|fail|"*) FAILED=$((FAILED+1)) ;; esac
    done
    rift_emit doctor.rechecked "checks=patch,staged-copy,engine"
  fi
fi

if [ "$AS_JSON" -eq 1 ]; then
  python3 - "${RESULTS[@]}" <<'PY'
import json, sys
rows = []
for item in sys.argv[1:]:
    name, status, detail, fix = item.split("|", 3)
    rows.append({"check": name, "status": status, "detail": detail, "fix": fix or None})
print(json.dumps({"failed": sum(1 for r in rows if r["status"] == "fail"), "checks": rows}, indent=2))
PY
else
  for row in "${RESULTS[@]}"; do
    IFS='|' read -r name status detail fix <<< "$row"
    case "$status" in
      ok)   printf '[✓] %s: %s\n' "$name" "${detail%%; *}"; case "$detail" in *"; "*) printf '    %s\n' "${detail#*; }" ;; esac ;;
      skip) printf '[-] %s: %s\n' "$name" "$detail" ;;
      *)    printf '[✗] %s: %s\n' "$name" "${detail%%; *}"; case "$detail" in *"; "*) printf '    %s\n' "${detail#*; }" ;; esac
            [ -n "$fix" ] && printf '    fix: %s\n' "$fix" ;;
    esac
  done
  if [ "$FAILED" -eq 0 ]; then
    echo "rift doctor: all checks passed."
  else
    echo "rift doctor: ${FAILED} check(s) failed."
  fi
fi
rift_emit doctor.summary "failed=$FAILED" "checks=${#RESULTS[@]}"
[ "$FAILED" -eq 0 ]
