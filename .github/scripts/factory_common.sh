#!/usr/bin/env bash
set -uo pipefail

# RIFT (phase 1): the one pattern table for the free-tier wall. Upstream wording
# drift lands in rift_patterns.sh, not in a copy of the regex here.
# shellcheck source=rift_patterns.sh
_RIFT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$_RIFT_DIR/rift_patterns.sh" ] && . "$_RIFT_DIR/rift_patterns.sh"

# --- Shared library for the Wazi Code CI template -----------------------------
# Everything here is project-agnostic: model policy, one attached engine call,
# quota self-heal, rate-limit detection, artifact/log helpers.
#
# The issue-drain stop-condition machinery (lane scopes, P0/P1/P2 severity
# queries, shared drain decisions) that this library carried in the original
# factory repo is deliberately NOT part of the template — see
# docs/06-ADVANCED-FACTORY.md for the pattern if you want to rebuild it.

# --- Model policy -------------------------------------------------------------
# Single source of truth for the template's free-model policy. The Muse Amber
# fallback is resolved DYNAMICALLY from `opencode models` at runtime — an ID
# is never hardcoded, so an unlisted/renamed model can never be selected.
FACTORY_BASE_MODEL="opencode/deepseek-v4.1-flash-free"

# Emit the live `opencode models` catalog (empty string when unavailable).
factory_models_catalog() {
  opencode models 2>/dev/null || true
}

# Resolve the Muse Amber free fallback from the live catalog: prefer a 1.1
# free entry, then any muse-amber. If Muse Amber is absent (or the catalog is
# unavailable), fall back cleanly to the DeepSeek V4.1 Flash base model.
resolve_muse_amber_model() {
  local catalog candidate
  catalog="$(factory_models_catalog)"
  if [ -n "$catalog" ]; then
    candidate="$(printf '%s\n' "$catalog" | python3 -c '
import re
import sys

best = None
for line in sys.stdin.read().splitlines():
    # Live catalog names the family "muse-ember" (also matches "amber" —
    # the same model family under either spelling) with a -free suffix.
    match = re.search(r"\S*muse\S*(?:amber|ember)\S*", line, flags=re.I)
    if match is None:
        continue
    model_id = match.group(0)
    score = 0
    if re.search(r"1\.1", model_id, flags=re.I):
        score += 2
    if re.search(r"free", model_id, flags=re.I):
        score += 1
    key = (-score, len(model_id), model_id)
    if best is None or key < best[0]:
        best = (key, model_id)
if best is not None:
    print(best[1])
' 2>/dev/null || true)"
    if [ -n "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  fi
  echo "$FACTORY_BASE_MODEL"
}

# Next lighter variant in the #high -> #xhigh -> base chain. Empty when the
# model has no `#variant` suffix left to fall back from.
next_variant_fallback() {
  local model="$1"
  case "$model" in
    *"#high") echo "${model%#*}#xhigh" ;;
    *"#xhigh"|"#"*) echo "${model%%#*}" ;;
    *) echo "" ;;
  esac
}

# --- One attached engine call --------------------------------------------------
run_opencode_live() {
  local model="$1"
  local budget_minutes="$2"
  local prompt_file="$3"
  local event_log="$4"
  local error_log="$5"

  # Wazi engine (OpenCode v3) notes:
  # - Every invocation attaches to the background service the Wazi desktop
  #   app owns (start_wazi_app.sh launched it; discovery via
  #   ~/.local/state/opencode/service.json). The app's egress gateway rides
  #   the engine traffic behind a probe-verified WARP exit and its watchdog
  #   rotates to a fresh exit whenever the free-tier window is exhausted —
  #   no per-call proxy wiring here (the app owns egress, not the runner).
  # - `--auto/--archived/--format json/--model provider/model#variant` are
  #   all v3-compatible.
  # - stdin is </dev/null: the v3 CLI polls stdin for piped input whenever no
  #   TTY is attached and would block forever on an open, never-EOF pipe.
  # - Output is captured to FILES, not pipes: the background service is a
  #   grandchild process, and a piped capture can block on EOF forever after
  #   a budget-timeout kill. File capture keeps budget-kill semantics intact.
  local raw_out="/tmp/.oc-raw-$$.jsonl"
  local raw_err="/tmp/.oc-raw-$$.stderr"
  timeout --signal=TERM --kill-after=60s "${budget_minutes}m" \
    opencode run --auto --archived --format json \
    --model "$model" \
    "$(cat "$prompt_file")" \
    </dev/null >"$raw_out" 2>"$raw_err"
  local rc=$?
  cat "$raw_out" >> "$event_log"
  cat "$raw_err" >> "$error_log"
  # Post-run filtered tail (the process tree has exited, so no live pipe is
  # involved). Full JSONL + stderr still land in the uploaded artifacts.
  tail -n 200 "$raw_out" | python3 -u -c '
import json
import sys

for line in sys.stdin:
    value = line.strip()
    if not value:
        continue
    try:
        event = json.loads(value)
    except json.JSONDecodeError:
        print(value[:400], flush=True)
        continue
    kind = event.get("type") or event.get("event") or "event"
    if kind in {"tool_use", "tool_call", "tool", "step_start", "step_finish", "error"}:
        name = event.get("name") or event.get("tool") or ""
        message = event.get("message") or event.get("error") or ""
        print(f"[opencode:{kind}] {name} {str(message)[:200]}".strip(), flush=True)
    elif kind in {"text", "message", "assistant"}:
        text = event.get("text") or event.get("content") or ""
        if text:
            print(str(text)[:400], flush=True)
    else:
        print(f"[opencode:{kind}] {value[:240]}", flush=True)
' || true
  rm -f "$raw_out" "$raw_err"
  return "$rc"
}

# Heal the app-managed egress after a free-limit hit: the Wazi desktop app's
# own watchdog rotates to a fresh probe-verified WARP exit (its usage
# auto-reset scans the engine log every 2s); this helper waits for that
# rotation, bounces the app so the engine re-binds through the new exit, and
# verifies a live probe. Returns 1 (caller falls back to the model-rotation
# path) when the heal cannot be completed — never fatal.
factory_wazi_app_heal() {
  if [ ! -f .github/scripts/start_wazi_app.sh ]; then
    return 1
  fi
  if ! bash .github/scripts/start_wazi_app.sh heal 2>&1; then
    echo "::warning::Wazi app egress heal did not verify; falling back to model rotation." >&2
    return 1
  fi
  echo "::notice::Wazi app healed: engine re-bound behind a fresh verified exit (per-IP free-tier window reset)."
  return 0
}

# Detect a fast-fail free-tier wall from the OpenCode JSONL event log and
# stderr log. $1 = event log, $2 = stderr log, $3 = elapsed seconds, $4 = max
# elapsed for a "fast" fail. RIFT (phase 1): the wall is what the pattern table
# calls `wall`; a bare 429 is not the wall, a content-filter refusal is not
# either.
opencode_hit_rate_limit() {
  local event_log="$1" stderr_log="$2" elapsed="$3" max_elapsed="$4"
  [ "$elapsed" -lt "$max_elapsed" ] || return 1
  [ -f "$event_log" ] || [ -f "$stderr_log" ] || return 1
  { cat "$event_log" 2>/dev/null || true; cat "$stderr_log" 2>/dev/null || true; } \
    | rift_is_wall -
}

# --- Artifact / log helpers ----------------------------------------------------
prune_artifacts() {
  local prefix="$1"
  local keep_existing="${2:-2}"
  local repository="${GITHUB_REPOSITORY:-}"
  if [ -z "$repository" ] || ! command -v gh >/dev/null 2>&1; then
    echo "::warning::Cannot prune artifacts: repository context or gh CLI is unavailable."
    return 0
  fi
  local artifact_data
  if ! artifact_data="$(gh api "repos/${repository}/actions/artifacts?per_page=100")"; then
    echo "::warning::Unable to list workflow artifacts for pruning."
    return 0
  fi
  local stale_ids
  stale_ids="$(python3 -c '
import json
import sys

prefix = sys.argv[1]
keep = int(sys.argv[2])
items = json.load(sys.stdin).get("artifacts", [])
items = sorted(
    (item for item in items if item.get("name", "").startswith(prefix)),
    key=lambda item: item.get("created_at", ""),
    reverse=True,
)
for item in items[keep:]:
    print(item["id"])
' "$prefix" "$keep_existing" <<< "$artifact_data")" || {
    echo "::warning::Unable to parse workflow artifact inventory."
    return 0
  }
  while IFS= read -r artifact_id; do
    [ -n "$artifact_id" ] || continue
    if ! gh api --method DELETE "repos/${repository}/actions/artifacts/${artifact_id}" >/dev/null; then
      echo "::warning::Could not delete old artifact ${artifact_id}."
    fi
  done <<< "$stale_ids"
}

package_logs() {
  local artifact_path="$1"
  shift
  local -a existing_files=()
  local path
  mkdir -p "$(dirname "$artifact_path")"
  for path in "$@"; do
    if [ -f "$path" ]; then
      existing_files+=("$path")
    fi
  done
  if [ "${#existing_files[@]}" -eq 0 ]; then
    echo "No run logs exist to package at ${artifact_path}." >&2
    return 1
  fi
  tar -czf "$artifact_path" -- "${existing_files[@]}"
}

append_step_summary() {
  local heading="$1"
  local result="$2"
  local branch="$3"
  local detail="$4"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      printf '## %s\n\n' "$heading"
      printf '| Result | Branch | Detail |\n|---|---|---|\n'
      printf '| %s | `%s` | %s |\n' "$result" "$branch" "$detail"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}
