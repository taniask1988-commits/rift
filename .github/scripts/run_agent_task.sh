#!/usr/bin/env bash
set -uo pipefail
# Generic autonomous-agent task runner on top of the Wazi Code app.
#
# Every turn is one attached `opencode run` through the app's background
# service, so the app's egress gateway carries the engine traffic behind its
# probe-verified WARP exit. When a turn hits the anonymous free-tier per-IP
# window ("Free usage limit reached" / provider.free-limit), the app is asked
# to heal (its watchdog rotates to a fresh verified exit; we bounce it so the
# engine re-binds) and the SAME turn is retried. Model-variant fallback is the
# last resort when a heal cannot complete.
#
# Turn continuity: every turn is a fresh engine session, so durable state must
# live on the FILESYSTEM (the agent reads/writes the workspace). The tail of
# the previous turn's assistant output is embedded into the next turn's
# prompt so the agent keeps the thread without re-reading everything.
#
# Inputs (environment):
#   TASK_PROMPT_FILE     path to the task file (or set TASK_PROMPT instead)
#   TASK_PROMPT          inline task text (overrides TASK_PROMPT_FILE)
#   TASK_TURNS           sequential agent calls (default 6; 1 = single-shot)
#   TASK_MODEL           default opencode/deepseek-v4.1-flash-free#high
#   TASK_BUDGET_MINUTES  per-turn wall-clock budget (default 25)
#   TASK_HEAL_RETRIES    extra heal+retry attempts per turn (default 3)
#   TASK_ARTIFACT_DIR    where logs/summaries land (default /tmp/wazi-task)
#   TASK_CONTEXT_TAIL_CHARS  chars of previous turn output carried forward
#                             (default 1500; 0 disables carry)

ROOT="$(git rev-parse --show-toplevel)" || exit 2
cd "$ROOT" || exit 2
source .github/scripts/factory_common.sh

TASK_TURNS="${TASK_TURNS:-6}"
TASK_MODEL="${TASK_MODEL:-opencode/deepseek-v4.1-flash-free#high}"
TASK_BUDGET_MINUTES="${TASK_BUDGET_MINUTES:-25}"
TASK_HEAL_RETRIES="${TASK_HEAL_RETRIES:-3}"
TASK_ARTIFACT_DIR="${TASK_ARTIFACT_DIR:-/tmp/wazi-task}"
TASK_CONTEXT_TAIL_CHARS="${TASK_CONTEXT_TAIL_CHARS:-1500}"
EGRESS_JSON="$HOME/.config/ai.wazicode.desktop/egress/egress.json"

log() { echo "[agent-task] $*"; }

# --- task text -----------------------------------------------------------------
if [ -n "${TASK_PROMPT:-}" ]; then
  TASK_TEXT="$TASK_PROMPT"
elif [ -n "${TASK_PROMPT_FILE:-}" ] && [ -f "$TASK_PROMPT_FILE" ]; then
  TASK_TEXT="$(cat "$TASK_PROMPT_FILE")"
else
  log "::error:: provide the task via TASK_PROMPT or TASK_PROMPT_FILE (see tasks/example-task.md)."
  exit 2
fi
if [ -z "$TASK_TEXT" ]; then
  log "::error:: the task text is empty."
  exit 2
fi

mkdir -p "$TASK_ARTIFACT_DIR"
EVENT_LOG="$TASK_ARTIFACT_DIR/opencode-events.jsonl"
ERROR_LOG="$TASK_ARTIFACT_DIR/opencode-stderr.log"
: > "$EVENT_LOG"; : > "$ERROR_LOG"

# --- egress state readers (evidence for the run summary) ------------------------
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

# Did the engine answer the free-tier wall anywhere in this turn's logs?
# RIFT (phase 1): through the pattern table (rift_patterns.sh, sourced by
# factory_common.sh), so a bare 429 or a content-filter refusal is not a wall.
turn_hit_free_limit() {
  rift_is_wall "$turn_event_log"
}

# Extract the assistant's text output from a turn's JSONL event log and keep
# only the trailing TASK_CONTEXT_TAIL_CHARS characters for the next turn.
turn_output_tail() {
  python3 - "$turn_event_log" "$TASK_CONTEXT_TAIL_CHARS" <<'PY'
import json
import sys

path, tail_chars = sys.argv[1], int(sys.argv[2])
texts = []
try:
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            value = line.strip()
            if not value:
                continue
            try:
                event = json.loads(value)
            except json.JSONDecodeError:
                continue
            kind = event.get("type") or event.get("event") or ""
            if kind in {"text", "message", "assistant"}:
                text = event.get("text") or event.get("content") or ""
                if text:
                    texts.append(str(text))
except OSError:
    pass
joined = "\n".join(texts).strip()
if tail_chars > 0:
    print(joined[-tail_chars:])
else:
    print("")
PY
}

build_turn_prompt() {
  local turn="$1" total="$2" prev_tail="$3" prompt_file="$4"
  {
    printf '%s\n\n' "$TASK_TEXT"
    echo "----------------------------------------------------------------"
    echo "AUTONOMOUS RUN BOOK — this job is split into ${total} sequential turns and this is turn ${turn}."
    echo "- You are in the repository/workspace root; earlier turns may have left work on disk. Inspect before acting."
    echo "- Complete the next coherent chunk of the task, then stop and report."
    echo "- Maintain a running PROGRESS.md: append what this turn changed and what remains."
    if [ "$total" -gt 1 ]; then
      echo "- Keep your final answer short; it is carried into the next turn."
    fi
    if [ -n "$prev_tail" ]; then
      echo
      echo "END OF PREVIOUS TURN'S OUTPUT (context):"
      echo "$prev_tail"
    fi
  } > "$prompt_file"
}

# --- run the turns --------------------------------------------------------------
log "app state before the run:"
bash .github/scripts/start_wazi_app.sh status 2>&1 | sed 's/^/  | /' || true

ROTS_START="$(egress_rotations)"
OK=0; HEALED=0; FAILED=0; FIRST_HEAL_AT=""
START_TS="$(date +%s)"
PREV_TAIL=""

turn=1
while [ "$turn" -le "$TASK_TURNS" ]; do
  turn_event_log="$TASK_ARTIFACT_DIR/turn_${turn}.events.jsonl"
  turn_error_log="$TASK_ARTIFACT_DIR/turn_${turn}.stderr"
  : > "$turn_event_log"; : > "$turn_error_log"
  prompt_file="$TASK_ARTIFACT_DIR/turn_${turn}.prompt.md"
  build_turn_prompt "$turn" "$TASK_TURNS" "$PREV_TAIL" "$prompt_file"

  model_in_use="$TASK_MODEL"
  attempt=1
  max_attempts=$(( TASK_HEAL_RETRIES + 1 ))
  turn_ok=0

  while [ "$attempt" -le "$max_attempts" ]; do
    turn_start="$(date +%s)"
    printf '[agent-task] turn %d/%d attempt %d/%d on %s...\n' \
      "$turn" "$TASK_TURNS" "$attempt" "$max_attempts" "$model_in_use"

    rc=0
    run_opencode_live "$model_in_use" "$TASK_BUDGET_MINUTES" \
      "$prompt_file" "$turn_event_log" "$turn_error_log" || rc=$?
    turn_elapsed=$(( $(date +%s) - turn_start ))

    if [ "$rc" -eq 0 ]; then
      turn_ok=1
      printf '[agent-task] turn %d/%d: ok (%ds, attempt %d)\n' \
        "$turn" "$TASK_TURNS" "$turn_elapsed" "$attempt"
      break
    fi

    if turn_hit_free_limit; then
      printf '[agent-task] turn %d/%d: free-tier window hit — app self-heal engaged\n' \
        "$turn" "$TASK_TURNS"
      [ -z "$FIRST_HEAL_AT" ] && FIRST_HEAL_AT="turn ${turn}"
      if factory_wazi_app_heal; then
        HEALED=$((HEALED+1))
        # fall through: same turn, same model, fresh exit
      fi
    else
      printf '[agent-task] turn %d/%d: no answer in %ds (rc=%d)\n' \
        "$turn" "$TASK_TURNS" "$turn_elapsed" "$rc"
      # Wedged service or transient engine failure: bounce via heal first.
      factory_wazi_app_heal || true
    fi
    # Last resort on the final allowed attempt: drop to a lighter model
    # variant (or the catalog-resolved fallback) so one stuck model family
    # can never cost the whole turn.
    if [ "$attempt" -eq "$max_attempts" ]; then
      lighter="$(next_variant_fallback "$model_in_use")"
      if [ -n "$lighter" ] && [ "$lighter" != "$model_in_use" ]; then
        model_in_use="$lighter"
        printf '[agent-task] falling back to lighter model variant: %s\n' "$model_in_use"
      elif [ "$model_in_use" = "$TASK_MODEL" ]; then
        model_in_use="$(resolve_muse_amber_model)"
        printf '[agent-task] falling back to catalog-resolved model: %s\n' "$model_in_use"
      fi
    fi
    attempt=$((attempt+1))
  done

  if [ "$turn_ok" -eq 1 ]; then
    OK=$((OK+1))
    PREV_TAIL="$(turn_output_tail)"
  else
    FAILED=$((FAILED+1))
    PREV_TAIL=""
    printf '[agent-task] turn %d/%d: FAILED after %d attempts\n' \
      "$turn" "$TASK_TURNS" "$max_attempts"
    tail -5 "$turn_error_log" 2>/dev/null | sed 's/^/  | /' >&2 || true
  fi

  # Consolidate the turn's logs into the run-level artifacts.
  cat "$turn_event_log" >> "$EVENT_LOG" 2>/dev/null || true
  cat "$turn_error_log" >> "$ERROR_LOG" 2>/dev/null || true
  turn=$((turn+1))
done

ROTS_END="$(egress_rotations)"
ELAPSED=$(( $(date +%s) - START_TS ))
{
  echo "=== Wazi agent task summary ==="
  echo "task_turns_ok: ${OK}/${TASK_TURNS}"
  echo "turns_healed_after_rotation: ${HEALED}"
  echo "turns_failed: ${FAILED}"
  echo "first_heal_at: ${FIRST_HEAL_AT:-none}"
  echo "app_rotations_during_run: ${ROTS_START} -> ${ROTS_END}"
  echo "exit_ips_seen: $(egress_exits)"
  echo "elapsed_s: ${ELAPSED}"
  if [ "$FAILED" -eq 0 ]; then
    echo "VERDICT: PASS — every turn answered; quota never stopped the workload."
  else
    echo "VERDICT: FAIL — ${FAILED} turn(s) failed even after app self-healing."
  fi
} | tee "$TASK_ARTIFACT_DIR/summary.txt"

append_step_summary "Wazi Agent Task" \
  "$([ "$FAILED" -eq 0 ] && echo PASS || echo FAIL)" \
  "turns: ${OK}/${TASK_TURNS} ok, ${HEALED} healed" \
  "rotations ${ROTS_START}->${ROTS_END}; elapsed ${ELAPSED}s; exits $(egress_exits)" \
  || true

log "app state after the run:"
bash .github/scripts/start_wazi_app.sh status 2>&1 | sed 's/^/  | /' || true

[ "$FAILED" -eq 0 ]
