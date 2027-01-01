#!/usr/bin/env bash
# The one pattern table for the free-tier wall, checked against what the engine
# really printed and against the families BRIEF.md section 8 lists.
#
# Order is part of the contract: a content-filter refusal is classified before
# the quota check, and a bare 429 is not the wall.
#
# Run:  bash verify/test_patterns.sh [-v]
# Exit: 0 when every case classifies as expected; 1 otherwise.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../.github/scripts/rift_patterns.sh
. "$ROOT/.github/scripts/rift_patterns.sh"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1

PASS=0; FAIL=0
case_of() {  # case_of <label> <want> <text>
  local got; got="$(printf '%s\n' "$3" | rift_classify_text -)"
  if [ "$got" = "$2" ]; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   $1 -> $got"
  else FAIL=$((FAIL+1)); echo "  FAIL $1: got '$got', want '$2' for: $3"; fi
}

echo "=== pattern table: free-tier wall, content filter first, bare 429 rejected ==="

# What the engine really prints at the wall, read from a kept receipt, not typed.
REAL="$(tr -d '\033' < "$ROOT/receipts/phase-0/sandbox/run-1/call_18.err" | sed -E 's/\[[0-9;]*m//g' | grep -i 'free usage' | head -1 | sed -E 's/^[[:space:]]+//')"
if [ -n "$REAL" ]; then
  case_of "the engine's real wall message (receipt run-1 call 18)" wall "$REAL"
else
  echo "  SKIP the real-message case: receipts/phase-0/sandbox/run-1/call_18.err not present"
fi

# Every family BRIEF.md section 8 names.
for text in \
  "Free usage limit reached." \
  "error: provider.free-limit" \
  "FreeUsageLimitError: the free window is used up" \
  "free usage reached for today" \
  "usage limit reached" \
  "daily free limit exceeded" \
  "free limit reached, try later" \
  "quota exhausted on this exit"; do
  case_of "brief family" wall "$text"
done
# A 429 counts only with free or quota wording near it.
case_of "429 with free context" wall "HTTP 429 Too Many Requests: free usage limit"
case_of "rate limit with quota context" wall "rate limit exceeded for the anonymous quota"
case_of "quota then 429" wall "quota window closed (429)"

# A 429 is a whole number, and the context is a whole word (review round 1, F5).
case_of "engine event line: input 4291 beside flash-free" other '{"timestamp":1769986429312,"tokens":{"input":4291},"modelID":"deepseek-v4.1-flash-free"}'
case_of "14290 free requests remaining" other "14290 free requests remaining"
case_of "4291 tokens used on the free tier" other "4291 tokens used on the free tier"
case_of "x429 beside free" other "x429 free"
case_of "429 beside flash-free only" other "HTTP 429 for deepseek-v4.1-flash-free"
case_of "free-tier 429" wall "free-tier 429"
case_of "status 429 for quota" wall "status 429 for quota"

# A bare 429 is not the wall.
case_of "bare 429" other "HTTP 429 Too Many Requests"
case_of "bare 429, digits only" other "429"
case_of "rate limit without quota wording" other "rate limit exceeded, retry after 30s"

# Ordinary answers and errors.
case_of "clean marker" other "SMOKE-7"
case_of "network error" other "Error: ECONNRESET"
case_of "content about quota without a limit" other "The quota system resets at midnight UTC."

# Content-filter refusals come first, even beside wall wording.
case_of "content filter" filtered "request blocked by the content filter"
case_of "content filter with dashes" filtered "content-filter blocked this prompt"
case_of "contentpolicy" filtered "ContentPolicyViolation"
case_of "responsibleai" filtered "ResponsibleAI policy check failed"
case_of "moderation" filtered "blocked by moderation"
case_of "safety filter" filtered "safety filter triggered"
case_of "filtered wins over wall" filtered "content filter: free usage limit reached"
# "safety" alone, in an ordinary answer, is not a refusal.
case_of "safety in ordinary text" other "For safety, keep backups."

# The consumers detect the wall through the table, not through a copy of it.
holds() {  # holds <label> <shell test>
  if eval "$2" >/dev/null 2>&1; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   $1"
  else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}
S="$ROOT/.github/scripts"
holds "the smoke script asks the table" "grep -q 'rift_is_wall' '$S/wazi_quota_smoke.sh'"
holds "the agent task asks the table" "grep -A1 '^turn_hit_free_limit()' '$S/run_agent_task.sh' | grep -q 'rift_is_wall'"
holds "the lifecycle probe asks the table" "grep -q 'rift_is_wall -' '$S/start_wazi_app.sh'"
holds "the factory library asks the table" "grep -q 'rift_is_wall -' '$S/factory_common.sh'"
holds "the doctor's probe asks the table" "grep -q 'rift_is_wall -' '$S/rift_doctor.sh'"
holds "no inline copy of the wall regex is left in a consumer" "! grep -qE 'free usage limit\\|provider\\.free-limit|\\\\b429\\\\b' '$S/wazi_quota_smoke.sh' '$S/run_agent_task.sh' '$S/factory_common.sh' '$S/start_wazi_app.sh' '$S/rift_doctor.sh'"
# And the library really classifies through the table when it is sourced.
T="$(mktemp -d /tmp/rift-patterns.XXXXXX)"
printf 'HTTP 429 Too Many Requests\n' > "$T/bare.err"
printf 'Error: Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.\n' > "$T/wall.err"
printf 'request blocked by the content filter: free usage limit\n' > "$T/filtered.err"
for case in bare:1 wall:0 filtered:1; do
  want="${case#*:}"
  got="$(cd "$T" && bash -c "set +u; . '$S/factory_common.sh'; opencode_hit_rate_limit /nonexistent '$T/${case%%:*}.err' 1 60" >/dev/null 2>&1; echo $?)"
  if [ "$got" = "$want" ]; then PASS=$((PASS+1)); [ $VERBOSE -eq 1 ] && echo "  ok   factory library classifies ${case%%:*} -> not-the-wall=$want"
  else FAIL=$((FAIL+1)); echo "  FAIL factory library classifies ${case%%:*}: got '$got', want '$want'"; fi
done
rm -rf "$T"

echo "=== $PASS cases hold, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
