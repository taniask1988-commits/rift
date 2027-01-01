#!/usr/bin/env bash
# rift doctor, shown red on a planted fault and green on a clean machine.
#
# A throwaway layout holds small fake files in the shapes the doctor reads, so
# this never touches the real install or the real app:
#   control          a clean layout                 -> exit 0, no check failed
#   planted, hash    the staged copy is corrupted   -> exit 1, names the staged copy
#   repair           --repair on the same layout    -> exit 0, the copy matches again
#   planted, patch   an unpatched CLI is staged     -> exit 1, names the patch state
#   planted, engine  the PATH binary is the wrong version -> exit 1, names the engine
#
# Run:  bash verify/test_doctor.sh [-v]
# Exit: 0 when every expectation holds; 1 otherwise.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOCTOR="$ROOT/.github/scripts/rift_doctor.sh"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1
T="$(mktemp -d /tmp/rift-doctor-test.XXXXXX)"
trap 'rm -rf "$T"' EXIT

# A fake engine binary: --version says v3.0.0; the patched CLI is a file with
# no Windows path in it; the unpatched one carries the marker the patcher removes.
mkdir -p "$T/wazi/app/wazicode-linux-x64/resources" "$T/home/.local/bin" \
         "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64" "$T/ev"
# `run` prints $FAKE_PROBE_TEXT on stderr and exits 1 when it is set; else exits 0 silently.
printf '#!/usr/bin/env bash\ncase "${1:-}" in --version) echo "opencode v3.0.0";; run) [ -n "${FAKE_PROBE_TEXT:-}" ] && printf "%%s\\n" "$FAKE_PROBE_TEXT" >&2 && exit 1; exit 0;; esac\nexit 0\n' > "$T/fake-opencode"
chmod +x "$T/fake-opencode"; cp "$T/fake-opencode" "$T/home/.local/bin/opencode"
# As in a real install, the PATH binary is a copy of the patched CLI (same hash).
cp "$T/fake-opencode" "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli"
cp "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"

run_doctor() {  # run_doctor <events-file> <args...> ; sets OUT, RC
  OUT="$(env -i PATH="$PATH" HOME="$T/home" WAZI_HOME="$T/wazi" OC_BIN="$T/home/.local/bin/opencode" \
        RIFT_EVENTS_FILE="$1" RIFT_RUN_DIR="$T/ev" ${FAKE_PROBE_TEXT:+FAKE_PROBE_TEXT="$FAKE_PROBE_TEXT"} \
        bash "$DOCTOR" --no-probe --only patch,staged-copy,engine "${@:2}" 2>&1)"
  RC=$?
}
run_doctor_full() {  # run_doctor_full <events-file> <args...> ; the doctor as a user runs it (no --only)
  OUT="$(env -i PATH="$PATH" HOME="$T/home" WAZI_HOME="$T/wazi" OC_BIN="$T/home/.local/bin/opencode" \
        RIFT_EVENTS_FILE="$1" RIFT_RUN_DIR="$T/ev" ${FAKE_PROBE_TEXT:+FAKE_PROBE_TEXT="$FAKE_PROBE_TEXT"} \
        bash "$DOCTOR" "${@:2}" 2>&1)"
  RC=$?
}

PASS=0; FAIL=0
expect() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   $1: $2"; else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$2', want '$3'"; fi; }

echo "=== rift doctor: control, planted faults, repair (throwaway layout) ==="

run_doctor "$T/ev/0.jsonl"
echo "control: clean layout"
expect "exit" "$RC" "0"
expect "no failed line" "$(printf '%s\n' "$OUT" | grep -c '✗')" "0"
[ $VERBOSE -eq 1 ] && printf '%s\n' "$OUT" | sed 's/^/    /'

printf 'CORRUPTED STAGED COPY — truncated and overwritten\n' > "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"
run_doctor "$T/ev/1.jsonl"
echo "planted: staged copy corrupted"
expect "exit" "$RC" "1"
expect "names the staged copy" "$(printf '%s\n' "$OUT" | grep -c '✗] staged copy')" "1"
expect "does not blame the patch" "$(printf '%s\n' "$OUT" | grep -c '✗] patch')" "0"
expect "event doctor.check staged-copy fail" "$(grep -c '"event":"doctor.check","check":"staged copy","status":"fail"' "$T/ev/1.jsonl")" "1"

run_doctor "$T/ev/2.jsonl" --repair
echo "repair: --repair on the same layout"
expect "exit" "$RC" "0"
expect "staged copy now matches" "$(cmp -s "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli" "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli" && echo yes || echo no)" "yes"
expect "event doctor.repair" "$(grep -c '"event":"doctor.repair"' "$T/ev/2.jsonl")" "1"

# repair with a second fault the repair cannot touch: this layout has no shims.
printf 'CORRUPTED STAGED COPY\n' > "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"
run_doctor_full "$T/ev/5.jsonl" --repair
echo "repair: --repair on a layout that also lacks the shims (not repairable)"
expect "exit" "$RC" "1"
expect "staged copy repaired" "$(printf '%s\n' "$OUT" | grep -c '✓] staged copy')" "1"
expect "the shims failure stays on the screen" "$(printf '%s\n' "$OUT" | grep -c '✗] shims')" "1"
expect "does not claim all passed" "$(printf '%s\n' "$OUT" | grep -c 'all checks passed')" "0"
expect "counts the failure" "$(printf '%s\n' "$OUT" | grep -c 'rift doctor: [1-9][0-9]* check(s) failed')" "1"

# the probe recognises the wall through the pattern table, not through a copy of a regex
( exec -a "ai.wazicode-fake --no-sandbox" sleep 60 ) & FAKE_APP_PID=$!
OUT="$(env -i PATH="$PATH" HOME="$T/home" WAZI_HOME="$T/wazi" OC_BIN="$T/home/.local/bin/opencode" \
      RIFT_EVENTS_FILE="$T/ev/6.jsonl" RIFT_RUN_DIR="$T/ev" FAKE_PROBE_TEXT='FreeUsageLimitError: free usage reached for this address' \
      bash "$DOCTOR" --only probe 2>&1)"; RC=$?
kill "$FAKE_APP_PID" 2>/dev/null
echo "probe: a wall text only the table knows (FreeUsageLimitError)"
expect "exit" "$RC" "1"
expect "names the free-tier window" "$(printf '%s\n' "$OUT" | grep -c '✗] probe: free-tier window exhausted')" "1"
expect "recommends the heal" "$(printf '%s\n' "$OUT" | grep -c 'fix: bash .*start_wazi_app.sh heal')" "1"
expect "does not recommend a bounce" "$(printf '%s\n' "$OUT" | grep -c 'bounce, then run the doctor')" "0"

printf 'UNPATCHED: C:\\Users\\diyon\\Downloads\\focuscode-main\\focuscode-main\\src\\node_modules\n' > "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli"
run_doctor "$T/ev/3.jsonl"
echo "planted: unpatched CLI"
expect "exit" "$RC" "1"
expect "names the patch check" "$(printf '%s\n' "$OUT" | grep -c '✗] patch')" "1"
expect "names the staged copy too (it differs and is unpatched)" "$(printf '%s\n' "$OUT" | grep -c '✗] staged copy')" "1"

cp "$T/fake-opencode" "$T/home/.local/bin/opencode"; printf '#!/usr/bin/env bash\ncase "${1:-}" in --version) echo "opencode v2.9.9";; esac\n' > "$T/home/.local/bin/opencode"
run_doctor "$T/ev/4.jsonl"
echo "planted: wrong engine version"
expect "exit" "$RC" "1"
expect "names the engine" "$(printf '%s\n' "$OUT" | grep -c '✗] engine')" "1"

# --only accepts every spelling of a check's name and runs what it names (review round 2, F2).
cp "$T/fake-opencode" "$T/home/.local/bin/opencode"
cp "$T/fake-opencode" "$T/wazi/app/wazicode-linux-x64/resources/opencode-cli"
cp "$T/fake-opencode" "$T/home/.config/ai.wazicode.desktop/cli/3.0.0-x64/opencode-cli"
run_doctor_full "$T/ev/7.jsonl" --no-probe --only Xvfb,"staged copy",ENGINE
echo "--only with mixed spellings runs every check it names"
expect "exit" "$RC" "0"
expect "runs Xvfb" "$(printf '%s\n' "$OUT" | grep -c '\[.\] Xvfb:')" "1"
expect "runs staged copy" "$(printf '%s\n' "$OUT" | grep -c '\[.\] staged copy:')" "1"
expect "runs engine" "$(printf '%s\n' "$OUT" | grep -c '\[.\] engine:')" "1"
expect "runs nothing else" "$(printf '%s\n' "$OUT" | grep -c '\[.\] ')" "3"
run_doctor_full "$T/ev/8.jsonl" --no-probe --only xvfb
expect "--only xvfb (lower case) runs the Xvfb check" "$(printf '%s\n' "$OUT" | grep -c '\[.\] Xvfb:')" "1"
run_doctor_full "$T/ev/9.jsonl" --no-probe --only nope
expect "--only with an unknown name exits 2" "$RC" "2"

echo "=== $PASS expectations hold, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
