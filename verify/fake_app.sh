#!/usr/bin/env bash
# A scripted stand-in for the Wazi Electron app process, for tests only.
#
# Installed as $WAZI_HOME/app/wazicode-linux-x64/ai.wazicode in a throwaway
# layout. Its only job is to exist under a command line that start_wazi_app.sh
# recognises (`pgrep -f "ai\.wazicode"`) and to go away when stopped. When
# $FAKE_ROTATE_AFTER_MS is set, it appends a rotation to the fake egress.json
# after that delay, so a test can exercise "rotation observed".
set -u
# When a trigger file ($FAKE_ROTATE_TRIGGER) appears, append one rotation to the
# fake egress.json and remove the trigger. A file, not an environment variable, so
# a test can fire a rotation while the app is already running.
if [ -n "${FAKE_ROTATE_TRIGGER:-}" ] && [ -f "${FAKE_EGRESS_JSON:-/nonexistent}" ]; then
  # This shell's pid is the app's pid for its whole life (exec keeps the pid).
  FAKE_APP_PID="$BASHPID"
  (
    # Stop watching when the app process that started us is gone, and take the
    # trigger with an atomic mv so that, if older watchers are still alive,
    # exactly one of them rotates.
    while [ ! -e "$FAKE_ROTATE_TRIGGER" ] && kill -0 "$FAKE_APP_PID" 2>/dev/null; do sleep 0.5; done
    kill -0 "$FAKE_APP_PID" 2>/dev/null || exit 0
    mv "$FAKE_ROTATE_TRIGGER" "$FAKE_ROTATE_TRIGGER.taken" 2>/dev/null || exit 0
    python3 - "$FAKE_EGRESS_JSON" <<'PY'
import json, os, sys, time
path = sys.argv[1]
state = json.load(open(path))
now = int(time.time() * 1000)
state.setdefault("rotations", []).append(now)
state.setdefault("history", []).append({"at": now, "transport": "fake", "ip": "203.0.113.1", "ok": True})
# The real app's rotations[] is a rolling window. When the file named by
# FAKE_ROTATE_KEEP_FILE holds a number, the fake keeps only that many, so a test
# can shrink the count while history grows. A file, read at rotation time, for
# the same reason as the trigger: the app instance that rotates was launched earlier.
keep_file = os.environ.get("FAKE_ROTATE_KEEP_FILE")
try:
    keep = open(keep_file).read().strip() if keep_file else ""
except OSError:
    keep = ""
if keep:
    state["rotations"] = state["rotations"][-int(keep):]
state["active"] = {"transport": "fake", "ip": "203.0.113.1"}
json.dump(state, open(path, "w"))
PY
    rm -f "$FAKE_ROTATE_TRIGGER.taken"
  ) &
fi
exec -a "ai.wazicode-fake --no-sandbox" sleep 600
