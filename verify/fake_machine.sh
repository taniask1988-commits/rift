#!/usr/bin/env bash
# A throwaway machine for the Wazi lifecycle scripts, shared by the tests in
# verify/. Sourced, not run. The caller sets ROOT (the repository root).
#
#   fake_machine_make <root> <service-port>
#       creates the layout install_wazi_cli.sh makes (the fake engine on PATH,
#       as the app's CLI and as the staged copy; the fake app; an empty
#       egress.json) and starts a local HTTP server that answers as the engine's
#       service port. Sets FAKE_HTTP_PID.
#   fake_machine_env <root> <service-port> <events-file>
#       prints the `env -i` arguments that point start_wazi_app.sh and
#       wazi_quota_smoke.sh at the machine. The caller's WAZI_ROTATION_WAIT_S,
#       WAZI_HEAL_PROBE_TRIES, WAZI_HEAL_MAX_EXITS, WAZI_GATEWAY_WAIT_S and
#       WAZI_HEAL_PROBE_SETTLE_S are passed through when set.
#   fake_machine_stop
#       stops the HTTP server.
#
# The fake engine takes one verdict per `run` from <root>/verdicts (see
# fake_engine.sh) and logs every run to <root>/engine.log. The fake app appends
# a rotation to the fake egress.json whenever <root>/rotate-now appears (see
# fake_app.sh). Nothing here touches the real install or the real app: the
# scripts find the app through WAZI_APP_PATTERN, set to the fake's name.

FAKE_MACHINE_DISPLAY="${FAKE_MACHINE_DISPLAY:-:98}"

fake_machine_make() {
  local T="$1" port="$2"
  local egress="$T/home/.config/ai.wazicode.desktop/egress"
  mkdir -p "$T/home/.local/bin" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64" \
           "$egress" "$T/home/.local/state/opencode" \
           "$T/wazi/app/wazicode-linux-x64/resources" "$T/run"
  install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/home/.local/bin/opencode"
  install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli"
  install -m 0755 "$ROOT/verify/fake_app.sh" "$T/wazi/app/wazicode-linux-x64/ai.wazicode"
  install -m 0755 "$ROOT/verify/fake_engine.sh" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"
  cat > "$egress/egress.json" <<'JSON'
{"routing": true, "autoRotate": true, "gatewayPort": 48124, "rotations": [], "history": [], "buckets": {}}
JSON
  python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 &
  FAKE_HTTP_PID=$!
  sleep 1
}

fake_machine_env() {
  local T="$1" port="$2" events="$3"
  printf '%s ' \
    "PATH=${SLOW_PATH_PREFIX:+$SLOW_PATH_PREFIX:}$PATH" "HOME=$T/home" "WAZI_HOME=$T/wazi" \
    "WAZI_DISPLAY=$FAKE_MACHINE_DISPLAY" "WAZI_APP_LOG=$T/app.log" \
    "RIFT_EVENTS_FILE=$events" "RIFT_RUN_DIR=$T/run" \
    "FAKE_VERDICTS=$T/verdicts" "FAKE_LOG=$T/engine.log" "FAKE_SERVICE_URL=http://127.0.0.1:$port" \
    "FAKE_EGRESS_JSON=$T/home/.config/ai.wazicode.desktop/egress/egress.json" \
    "FAKE_ROTATE_TRIGGER=$T/rotate-now" \
    "WAZI_ROTATION_WAIT_S=${WAZI_ROTATION_WAIT_S:-4}" "WAZI_HEAL_PROBE_SETTLE_S=${WAZI_HEAL_PROBE_SETTLE_S:-0}" \
    "WAZI_GATEWAY_WAIT_S=${WAZI_GATEWAY_WAIT_S:-0}" "WAZI_SERVICE_WAIT_S=20" \
    ${WAZI_HEAL_PROBE_TRIES:+"WAZI_HEAL_PROBE_TRIES=$WAZI_HEAL_PROBE_TRIES"} \
    ${WAZI_HEAL_MAX_EXITS:+"WAZI_HEAL_MAX_EXITS=$WAZI_HEAL_MAX_EXITS"} \
    "FAKE_ROTATE_KEEP_FILE=$T/rotate-keep" \
    ${FAKE_WALL_ROTATES:+"FAKE_WALL_ROTATES=$FAKE_WALL_ROTATES"} \
    "WAZI_APP_PATTERN=ai\\.wazicode-fake"
  printf '\n'
}

fake_machine_stop() {
  [ -n "${FAKE_HTTP_PID:-}" ] && kill "$FAKE_HTTP_PID" 2>/dev/null
  return 0
}
