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
    # With FAKE_WALL_ROTATES the engine's wall answer makes the app rotate, as
    # the real app does when its watchdog sees the limit: the next rotation is
    # requested by the probe that needs it, not by a clock.
    [ -n "${FAKE_WALL_ROTATES:-}" ] && [ -n "${FAKE_ROTATE_TRIGGER:-}" ] && : > "$FAKE_ROTATE_TRIGGER"
    printf '\033[91m\033[1mError: \033[0mFree usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.\n' >&2
    exit 1 ;;
  err:*) printf '%s\n' "${verdict#err:}" >&2; exit 1 ;;
  hang:*) sleep "${verdict#hang:}"; exit 1 ;;
  other|*) exit 1 ;;
esac
