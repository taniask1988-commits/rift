#!/usr/bin/env bash
# A scripted stand-in for the Wazi Electron app process, for tests only.
#
# Installed as $WAZI_HOME/app/wazicode-linux-x64/ai.wazicode in a throwaway
# layout. Its only job is to exist under a command line that start_wazi_app.sh
# recognises (`pgrep -f "ai\.wazicode"`) and to go away when stopped. While it
# runs it watches a trigger file: every time the file appears, the fake app
# appends one rotation to the fake egress.json and removes the trigger, as the
# real app rotates whenever its watchdog sees the free-tier limit.
set -u
# When a trigger file ($FAKE_ROTATE_TRIGGER) appears, append one rotation to the
# fake egress.json and remove the trigger. A file, not an environment variable, so
# a test can fire a rotation while the app is already running.
#
# One watcher for the app's whole life, not one per launch. A watcher that
# handled one trigger and then stopped left a running app that ignored every
# later trigger until the next bounce; a heal waiting for one of those
# rotations ran out its whole wait. Whether that is what happened in GitHub run
# 53148056748 (heal scenario S10 saw no rotation in 20 s; not reproduced
# locally) is not known: this removes the mechanism either way.
if [ -n "${FAKE_ROTATE_TRIGGER:-}" ] && [ -f "${FAKE_EGRESS_JSON:-/nonexistent}" ]; then
  # This shell's pid is the app's pid for its whole life (exec keeps the pid).
  FAKE_APP_PID="$BASHPID"
  (
    # Stop when the app process that started us is gone. Take each trigger with
    # an atomic mv so that, if older watchers are still alive, exactly one of
    # them rotates for it.
    while kill -0 "$FAKE_APP_PID" 2>/dev/null; do
      while [ ! -e "$FAKE_ROTATE_TRIGGER" ] && kill -0 "$FAKE_APP_PID" 2>/dev/null; do sleep 0.5; done
      kill -0 "$FAKE_APP_PID" 2>/dev/null || exit 0
      if ! mv "$FAKE_ROTATE_TRIGGER" "$FAKE_ROTATE_TRIGGER.taken" 2>/dev/null; then sleep 0.5; continue; fi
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
    done
  ) &
fi
exec -a "ai.wazicode-fake --no-sandbox" sleep 600
