#!/usr/bin/env bash
# One table for the free-tier wall.
#
# Every RIFT script that recognises the anonymous free-tier limit reads these
# patterns; nothing else in the repository defines a quota regex. When the
# engine's wording drifts upstream (template docs/05, symptom A8), the new
# wording lands here once.
#
# Order matters and is fixed in rift_classify_text: a content-filter refusal
# is checked BEFORE the quota check, because a reply refused by a content
# filter says nothing about the window. A bare 429 is not a quota signal: it
# counts only with free or quota wording near it (RIFT_RE_QUOTA_429).
#
# Reference for the marker families: Wazi Code v4 crates/wazi-egress/src/
# usage_probe.rs and free_limit.rs (BRIEF.md sections 2.2 and 8).

# The wall, in the engine's own words. Case-insensitive.
RIFT_RE_FREE_LIMIT='free[ _-]?usage[ _-]?limit|provider\.free-limit|FreeUsageLimitError|free usage reached|usage limit reached|daily free limit|free limit reached|quota exhausted'
# A 429 or rate limit only counts as the wall when free/quota wording sits
# within about 80 characters of it on the same line.
# A 429 or a rate limit counts only as a whole number or word, and only beside
# "free" or "quota" as a word: an engine event line can hold "input":4291 beside
# the model name deepseek-v4.1-flash-free, and is not the wall (review round 1).
RIFT_RE_QUOTA_429='(^|[^0-9A-Za-z_])(429|rate[ _-]?limit)([^0-9A-Za-z_]|$).{0,80}(^|[^0-9A-Za-z_-])(free|quota)([^0-9A-Za-z_]|$)|(^|[^0-9A-Za-z_-])(free|quota)([^0-9A-Za-z_]|$).{0,80}(^|[^0-9A-Za-z_])(429|rate[ _-]?limit)([^0-9A-Za-z_]|$)'
# Content-filter refusals. Matched before the quota patterns.
RIFT_RE_CONTENT_FILTER='content[ _-]?filter|contentpolicy|responsible[ _-]?ai|moderation|safety (filter|system|block|settings)'

# rift_matches <stdin-'-'|path> <ERE>  -> exit 0 when the text matches (case-insensitive).
rift_matches() {
  if [ "$1" = "-" ]; then
    grep -qiE -- "$2"
  else
    grep -qiE -- "$2" "$1" 2>/dev/null
  fi
}

# rift_classify_text <stdin-'-'|path>  -> prints one of filtered|wall|other
# The content-filter check runs first; then the wall; anything else is other.
# The text is read once and handed to each check, because a check that reads
# stdin would leave nothing for the next one (a wall was misread as "other"
# that way in the first live run of phase 1).
rift_classify_text() {
  local input="${1:--}" text
  if [ "$input" = "-" ]; then text="$(cat)"; else text="$(cat "$input" 2>/dev/null)"; fi
  if printf '%s' "$text" | rift_matches - "$RIFT_RE_CONTENT_FILTER"; then echo filtered; return 0; fi
  if printf '%s' "$text" | rift_matches - "$RIFT_RE_FREE_LIMIT"; then echo wall; return 0; fi
  if printf '%s' "$text" | rift_matches - "$RIFT_RE_QUOTA_429"; then echo wall; return 0; fi
  echo other
}

# rift_is_wall <stdin-'-'|path> -> exit 0 when the text shows the wall.
rift_is_wall() { [ "$(rift_classify_text "${1:--}")" = "wall" ]; }
