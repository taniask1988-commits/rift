#!/usr/bin/env bash
# The cold-start bar (BRIEF.md section 7): RIFT's attached path against the bare
# opencode CLI on the same machine, with three ceilings:
#
#   warm total      < 20 s   an attached call's answer, app running
#   first token     < 8 s    the first answer line of that call
#   engine stage    < 5 s    `start_wazi_app.sh` re-run with the app already
#                            running (egress and engine verified, probe answered)
#
# The engine CLI prints a whole answer in one block, so "first token" is the
# first answer line after the CLI's header, and for short prompts it is the
# answer's arrival. The receipt says so.
#
# Usage:
#   bash scripts/cold_start_bar.sh <receipt-dir> bare    # before the app exists here
#   bash scripts/cold_start_bar.sh <receipt-dir> rift    # after the app is installed
#   bash scripts/cold_start_bar.sh <receipt-dir> verdict # read both back, apply the ceilings
#
# `rift` stops the app, times a cold start, re-runs start for the engine stage,
# then makes BAR_CALLS attached calls. Nothing here changes the install.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="${1:?receipt dir}"; MODE="${2:?bare|rift|verdict}"
BAR_CALLS="${BAR_CALLS:-5}"
BAR_MODEL="${WAZI_PROBE_MODEL:-opencode/deepseek-v4.1-flash-free}"
PROMPT="Reply with exactly FC_OK and nothing else."
export PATH="$HOME/.local/bin:$PATH"
mkdir -p "$DIR"

# One call: prints "<total-s> <first-answer-s> <answered 0|1>".
# The header line the CLI prints first ("> model") is not an answer line.
measure_call() {
  local out="/tmp/rift-bar-$$.out" t0 t1 rc first total answered
  t0="$(date +%s%3N)"
  opencode run --auto --archived --model "$BAR_MODEL" "$PROMPT" </dev/null >"$out" 2>&1
  rc=$?
  t1="$(date +%s%3N)"
  total="$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", (b - a) / 1000 }')"
  first="$total"   # the answer arrives as one block: its arrival is the first answer line
  if grep -q "FC_OK" "$out" 2>/dev/null; then answered=1; else answered=0; fi
  rm -f "$out"
  echo "$total $first $answered $rc"
}

run_calls() {  # run_calls <label> <count> ; appends "<label> <n> <total-s> <first-s> <answered> <rc>" lines
  local label="$1" n="$2" i r
  for i in $(seq 1 "$n"); do
    r="$(measure_call)"
    echo "$label $i $r" >> "$DIR/calls.tsv"
    echo "  $label call $i: total ${r%% *}s answered $(echo "$r" | cut -d' ' -f3)"
  done
}

case "$MODE" in
  bare)
    # The CLI alone: no app has been started on this machine, so no background
    # service exists and the CLI runs the engine itself.
    if [ -f "$HOME/.local/state/opencode/service.json" ]; then
      echo "::error:: a Wazi background service exists ($HOME/.local/state/opencode/service.json); run 'bare' before the app is ever started." >&2
      exit 2
    fi
    opencode --version | tee "$DIR/bare-version.txt"
    run_calls bare "$BAR_CALLS"
    ;;
  rift)
    {
      echo "cold_start_s	engine_stage_s	first_call_s"
      stop_app() { pkill -f 'ai\.wazicode' 2>/dev/null; pkill -f 'opencode-cli serve' 2>/dev/null; sleep 2; }
      stop_app
      t0="$(date +%s%3N)"
      bash "$ROOT/.github/scripts/start_wazi_app.sh" start >/dev/null 2>&1; cold_rc=$?
      t1="$(date +%s%3N)"
      cold="$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", (b - a) / 1000 }')"
      first="$(measure_call)"
      t0="$(date +%s%3N)"
      bash "$ROOT/.github/scripts/start_wazi_app.sh" start >/dev/null 2>&1; stage_rc=$?
      t1="$(date +%s%3N)"
      stage="$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", (b - a) / 1000 }')"
      echo "$cold	$stage	${first%% *}"
      echo "exit_codes	$cold_rc	$stage_rc"
    } > "$DIR/start.tsv"
    echo "  cold start: $(sed -n 2p "$DIR/start.tsv" | cut -f1)s (exit $(sed -n 3p "$DIR/start.tsv" | cut -f2)); first call $(sed -n 2p "$DIR/start.tsv" | cut -f3)s; engine stage warm: $(sed -n 2p "$DIR/start.tsv" | cut -f2)s (exit $(sed -n 3p "$DIR/start.tsv" | cut -f3))"
    run_calls rift "$BAR_CALLS"
    ;;
  verdict)
    python3 -I - "$DIR" <<'PY'
import sys
from pathlib import Path
d = Path(sys.argv[1])
calls = [l.split() for l in (d / "calls.tsv").read_text().splitlines() if l.strip()]
bare = [c for c in calls if c[0] == "bare"]
rift = [c for c in calls if c[0] == "rift"]
start = (d / "start.tsv").read_text().splitlines()
cold, stage, first = (float(x) for x in start[1].split("\t"))
cold_rc, stage_rc = (int(x) for x in start[2].split("\t")[1:])
def stats(rows):
    totals = [float(r[2]) for r in rows]
    return (max(totals), sum(totals) / len(totals), sum(int(r[4]) for r in rows)) if rows else (0.0, 0.0, 0)
bt, ba, bok = stats(bare)
rt, ra, rok = stats(rift)
lines = [
    ("bare opencode: calls answered", f"{bok}/{len(bare)}"),
    ("bare opencode: answer, max / avg s", f"{bt:.1f} / {ba:.1f}"),
    ("rift cold start s (start script, app stopped)", f"{cold:.1f}"),
    ("rift first call after the cold start s", f"{first:.1f}"),
    ("rift engine stage warm s (start re-run, app running)", f"{stage:.1f}"),
    ("rift attached: calls answered", f"{rok}/{len(rift)}"),
    ("rift attached: answer, max / avg s", f"{rt:.1f} / {ra:.1f}"),
]
checks = [
    ("warm total < 20 s", rt < 20 and rok == len(rift) and len(rift) > 0),
    ("first token < 8 s", rt < 8 and rok == len(rift) and len(rift) > 0),
    ("engine stage < 5 s warm", stage < 5 and stage_rc == 0),
    ("cold start ended ready", cold_rc == 0),
]
out = ["=== cold-start bar: rift attached vs bare opencode, same machine ==="]
out += [f"{k}: {v}" for k, v in lines]
out += [f"  {'PASS' if ok else 'FAIL'}  {k}" for k, ok in checks]
out += [f"note: the engine CLI prints an answer in one block; first token is the answer's arrival for a short prompt.",
        f"BAR: {'PASS' if all(ok for _, ok in checks) else 'FAIL'}"]
text = "\n".join(out)
(d / "verdict.txt").write_text(text + "\n")
print(text)
sys.exit(0 if all(ok for _, ok in checks) else 1)
PY
    ;;
  *) echo "usage: $0 <receipt-dir> bare|rift|verdict" >&2; exit 2 ;;
esac
