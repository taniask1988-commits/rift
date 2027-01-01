# GitHub run 53088972289 — the run that found F7 (branch `phase-1`, commit before the fix)

- Workflow: Wazi Quota Smoke, 150 calls, `ubuntu-latest`, 2027-01-01 04:32–04:45 UTC.
- Result: **FAIL** — `calls_ok: 145/150`, `calls_healed_after_rotation: 4`, `calls_failed: 1` (call 40).
- Artifact: `wazi-quota-smoke-53088972289` (id 18382545377), downloaded with `gh run download`.
  `events.jsonl` and `summary.txt` are the artifact's files unchanged; `github-run.log` is the
  workflow log with the step and time columns kept and blank lines dropped.

## What happened (events.jsonl)

| offset | event | meaning |
|---|---|---|
| +110.6s | `call` seq 40 `verdict=wall` on the direct route | the free window of the runner's own IP is used up (call 40, as in the sandbox) |
| +120.9s | `rotation.observed` 0 → 1, exit `104.28.228.78` | the app rotated |
| +128.9s | `bounce.done` (8.0s) | engine re-bound |
| +145.6s | `gateway.ready` (16s) | the gateway carries traffic |
| +146.4s | `probe` `verdict=wall` | **the exit we rotated to already answers with the wall** |
| +146.3s | `heal.failed` after one probe | the heal treated that as final; call 40 is lost |
| +148.0s | next `heal.begin` | call 41 hits the same wall, heals again |
| +172.3s | `rotation.observed` 1 → 2 | the next exit works: calls 41–140 answer |

The other four heals verified on their first probe (43–50s each). The second heal also shows
`gateway.timeout` after 60s followed by a probe that answered after 70s: the probe, not the
gateway check, is what decides.

## What it changed

`do_heal` now tries up to `WAZI_HEAL_MAX_EXITS` (3) exits: an exit whose probe answers with the
wall is recorded as `heal.exhausted` and the heal waits for the next rotation, bounces and probes
again. The validator (`scripts/events_evidence.py`) also rejected this run's `heal.seconds`
(lines were stamped after their field reads); fixed in the same commit.

Recount: `python3 -I scripts/smoke_evidence.py --archived <dir with the call files>` is not
possible here because only call 39–41 are kept; the artifact's own `summary.txt` is the record.
