#!/usr/bin/env bash
# RIFT events — one JSON object per line, appended to $RIFT_EVENTS_FILE.
#
# Sourced by the lifecycle scripts (start_wazi_app.sh, wazi_quota_smoke.sh,
# rift_doctor.sh). It prints nothing and fails silently, so a script's own text
# output stays byte for byte what the template printed. The file defaults to
# events.jsonl beside the smoke's call files, so the upstream workflow's
# artifact upload carries it without a workflow change.
#
#   rift_emit <event> [key=value ...]
#
# Values that look like numbers are written unquoted; everything else is a
# JSON string with backslashes, quotes, tabs and newlines escaped. Field names
# and event names are fixed tokens from docs/events.md, never free text.
#
# Env: RIFT_EVENTS_FILE (default ${RIFT_RUN_DIR:-/tmp/wazi-smoke}/events.jsonl).
#
# A line is stamped when it is written, after its arguments were expanded. An
# argument that runs a program therefore makes the stamp late. Scripts that
# have egress_rotations/egress_transport/egress_exit_ip use rift_emit_egress
# and rift_emit_since, which read those fields first and stamp last.

RIFT_RUN_DIR="${RIFT_RUN_DIR:-/tmp/wazi-smoke}"
RIFT_EVENTS_FILE="${RIFT_EVENTS_FILE:-$RIFT_RUN_DIR/events.jsonl}"

rift_emit() {
  local event="$1"; shift
  [ -n "${RIFT_EVENTS_FILE:-}" ] || return 0
  local dir; dir="$(dirname -- "$RIFT_EVENTS_FILE")"
  mkdir -p "$dir" 2>/dev/null || return 0
  local ts; ts="$(date +%s%3N 2>/dev/null)" || return 0
  local json="{\"ts\":${ts},\"event\":\"${event}\""
  local kv k v
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//$'\t'/ }"; v="${v//$'\n'/ }"
    if [[ "$v" =~ ^(-?[1-9][0-9]*|0)([.][0-9]+)?$ ]]; then
      json="${json},\"${k}\":${v}"
    else
      json="${json},\"${k}\":\"${v}\""
    fi
  done
  printf '%s}\n' "$json" >> "$RIFT_EVENTS_FILE" 2>/dev/null || true
  RIFT_LAST_TS="$ts"
}

# Seconds between two millisecond timestamps, to one decimal, in shell only:
# no program is started between the two stamps and the line that carries them.
rift_ms_diff_s() {
  local ms=$(( $2 - $1 ))
  [ "$ms" -lt 0 ] && ms=0
  printf '%d.%d' $(( ms / 1000 )) $(( (ms % 1000) / 100 ))
}

# rift_emit_egress <event> [key=value ...]
#   rift_emit plus rotations, transport and exit_ip, read BEFORE the stamp.
rift_emit_egress() {
  local event="$1"; shift
  local rotations transport exit_ip
  rotations="$(egress_rotations)"; transport="$(egress_transport)"; exit_ip="$(egress_exit_ip)"
  rift_emit "$event" "$@" "rotations=$rotations" "transport=$transport" "exit_ip=$exit_ip"
}

# rift_emit_since <event> <start-ms> [key=value ...]
#   rift_emit_egress plus seconds= from <start-ms> to this line's own stamp.
rift_emit_since() {
  local event="$1" start="$2"; shift 2
  local rotations transport exit_ip now
  rotations="$(egress_rotations)"; transport="$(egress_transport)"; exit_ip="$(egress_exit_ip)"
  now="$(date +%s%3N)"
  rift_emit "$event" "$@" "seconds=$(rift_ms_diff_s "$start" "$now")" "rotations=$rotations" "transport=$transport" "exit_ip=$exit_ip"
}
