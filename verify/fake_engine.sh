#!/usr/bin/env bash
# A scripted stand-in for the Wazi engine CLI (`opencode`), for tests only.
#
# Installed as $HOME/.local/bin/opencode in a throwaway HOME, it answers the
# few subcommands start_wazi_app.sh and rift_doctor.sh use, and never touches
# the network or the real app. Each `run` takes the next verdict from the file
# in $FAKE_VERDICTS (one per line) and records the call in $FAKE_LOG, so a
# test can count how many probes a heal made.
#
# Verdicts:
#   ok            print FC_OK (or the SMOKE-n marker found in the prompt)
#   wall          print the engine's free-tier message, exit 1
#   other         print nothing, exit 1 (the phase-0 F1 signature)
#   err:<text>    print <text> on stderr, exit 1
#   hang:<secs>   sleep, then print nothing, exit 1
set -uo pipefail
FAKE_VERDICTS="${FAKE_VERDICTS:-/nonexistent}"
FAKE_LOG="${FAKE_LOG:-/tmp/fake-engine.log}"

newest_rotation() {  # the time of the newest rotation in the fake ledger, 0 when there is none
  python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as handle:
        state = json.load(handle)
    stamps = [item["at"] for item in state.get("history") or [] if isinstance(item.get("at"), int)]
    print(max(stamps) if stamps else 0)
except Exception:
    print(0)
' "${FAKE_EGRESS_JSON:-/nonexistent}" 2>/dev/null || echo 0
}

case "${1:-}" in
  --version) echo "opencode v3.0.0"; exit 0 ;;
  service)
    case "${2:-}" in
      status) echo "${FAKE_SERVICE_URL:-http://127.0.0.1:48123}"; exit 0 ;;
      stop) exit 0 ;;
      *) exit 0 ;;
    esac ;;
  models) echo "opencode/deepseek-v4.1-flash-free"; exit 0 ;;
  run) ;;
  *) exit 0 ;;
esac

# `run`: find the prompt (the last argument) and pick a verdict.
prompt="${!#}"
verdict="$(head -1 "$FAKE_VERDICTS" 2>/dev/null || echo other)"
if [ -s "$FAKE_VERDICTS" ]; then
  tail -n +2 "$FAKE_VERDICTS" > "$FAKE_VERDICTS.tmp" && mv "$FAKE_VERDICTS.tmp" "$FAKE_VERDICTS"
fi
printf '%s %s\n' "$(date +%s%3N)" "$verdict" >> "$FAKE_LOG"

case "$verdict" in
  ok)
    case "$prompt" in
      *SMOKE-*) suffix="${prompt##*SMOKE-}"; printf 'SMOKE-%s\n' "${suffix%%[!0-9]*}" ;;
      *) echo FC_OK ;;
    esac
    exit 0 ;;
  wall)
    # With FAKE_WALL_ROTATES a wall answer comes with the rotation it triggers
    # already in the ledger. The engine asks the fake app to rotate (the trigger
    # file, see fake_app.sh) and answers only after the rotation has landed, as
    # the real app rotates when its watchdog sees the limit. The heal therefore
    # meets the next rotation while it is still on the exit that answered with
    # the wall, which is the order a heal must carry its baseline across. An
    # answer that returned before the rotation landed left that order to timing.
    if [ -n "${FAKE_WALL_ROTATES:-}" ] && [ -n "${FAKE_ROTATE_TRIGGER:-}" ]; then
      before="$(newest_rotation)"; : > "$FAKE_ROTATE_TRIGGER"
      waited=0
      while [ "$(newest_rotation)" -le "$before" ] && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited+1)); done
    fi
    printf '\033[91m\033[1mError: \033[0mFree usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.\n' >&2
    exit 1 ;;
  err:*) printf '%s\n' "${verdict#err:}" >&2; exit 1 ;;
  hang:*) sleep "${verdict#hang:}"; exit 1 ;;
  other|*) exit 1 ;;
esac
