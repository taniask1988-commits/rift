# Runtime provenance — what was taken, from where

The quota-engine runtime in this repository (everything under `.github/scripts/`,
`.github/workflows/wazi-*`, `docs/01`–`docs/06`, `tasks/example-task.md`) is a
**verbatim copy** of the upstream template below. RIFT does not modify it until
Phase 1, and every later change is recorded here so the copy can be diffed
against upstream at any time.

| Field | Value |
|---|---|
| Upstream | <https://github.com/ranigain2-web/wazi-code-actions-template> |
| Commit | `c909c57e8618ce2c5bdfd72fc54986c44d0bc195` (2026-12-30, "Add .gitignore; drop stray __pycache__ artifacts") |
| Files | 18 (see list below) |
| Upstream license | **None.** The template ships no LICENSE file. The project owner authorized its use; this repository adds MIT (see `LICENSE`) with this attribution. |

## Files taken verbatim

```
.github/scripts/factory_common.sh          shared library: attached engine call, heal, model policy
.github/scripts/install_wazi_cli.sh        tarball download + SHA-256 gate + patch + layout
.github/scripts/run_agent_task.sh          multi-turn autonomous runner (filesystem = memory)
.github/scripts/start_wazi_app.sh          Xvfb + Electron lifecycle: start / bounce / heal / status
.github/scripts/test_wazi_patch_cli.py     patcher unit tests (synthetic binary, 3 tests)
.github/scripts/wazi_patch_cli.py          Windows build-path patcher (byte-length preserving)
.github/scripts/wazi_quota_smoke.sh        e2e quota hammer: marker per call, heal-retry-same-call
.github/workflows/wazi-agent-task.yml      240-min autonomous task workflow
.github/workflows/wazi-quota-smoke.yml     90-min quota smoke workflow
.gitignore                                 (__pycache__/, *.pyc)
README.md                                  -> kept at docs/runtime-README.md (unchanged content)
docs/01-ARCHITECTURE.md
docs/02-QUOTA-MODEL.md
docs/03-USAGE.md
docs/04-PATCH-NOTES.md
docs/05-TROUBLESHOOTING.md
docs/06-ADVANCED-FACTORY.md
tasks/example-task.md
```

## Change log (upstream -> RIFT)

| Phase | File | Change | Why |
|---|---|---|---|
| (import) | `README.md` | moved to `docs/runtime-README.md` | root README describes RIFT; the template's own README is kept intact |
| (import) | `.gitignore` | appended RIFT ignores | `.100x/` run state, local scratch |
| 0 | — | none | Phase 0 wires both workflows **unchanged**. Note: the import commit (`16f98c9`) named the upstream commit but not the missing upstream license; that note is in the license commit (`5d5b021`), in `LICENSE` and here, because pushed history is not rewritten. |
| 1 | `.github/scripts/start_wazi_app.sh` | sources `rift_events.sh` and writes lifecycle events (`docs/events.md`); new knob `WAZI_APP_PATTERN` (which process counts as the app); `heal` probes up to `WAZI_HEAL_PROBE_TRIES` (3) times after a bounce; `start` and `heal` wait for the loopback gateway after every bounce (`WAZI_GATEWAY_WAIT_S`, 60); `heal` tries up to `WAZI_HEAL_MAX_EXITS` (3) exits when a rotated-to exit already answers with the wall; a rotation is detected by the newest rotation time in the cumulative `history[]` instead of the length of the rolling `rotations[]` (which can shrink while a heal waits), that time is carried into the next exit's wait, the ledger is read once more when the wait ends, and the wait's default is 600 s instead of 240 s | Phase-0 findings F1 (one probe, then give-up) and F3 (gateway not carrying traffic yet); phase-1 findings F7 (GitHub run 53088972289, call 40), F8 and F9. `do_heal` was restructured for this (a loop over exits around a loop over probes; the template's function was 25 lines, ours 70), so an upstream change to it will not merge cleanly; every other change to the file is an insertion or a one-line change. Text output is unchanged unless a retry, a second exit or a failure happens; the failure line gains `; burned_exits=N` |
| 1 | `.github/scripts/wazi_quota_smoke.sh` | run dir from `RIFT_RUN_DIR`; a lock so two runs never share it; the previous run's files are archived to `RIFT_ARCHIVE_ROOT`; sources `rift_events.sh` and `rift_patterns.sh`; one retry of a transient failure (`WAZI_SMOKE_TRANSIENT_RETRY_S`); gives a call up to `WAZI_SMOKE_HEAL_TRIES` (2) heals before failing it (GitHub run 53129260847: a heal that ends on walled exits means the pool was burned at that moment, and the next heal found a fresh exit); stops after `WAZI_SMOKE_MAX_FAILS` (3) consecutive failures; one lock per user, so two runs cannot drive one app; summary gains `calls_answered:`, `events_file:`, `events_complete:` and `stopped_early:`; `PASS` needs a complete event log | Phase-0 findings F2, F5, F6. The call protocol (marker per call, verdict 0/2/3, heal-retry-same-call) and every existing summary line are unchanged |
| 1 | `.github/scripts/factory_common.sh` | sources `rift_patterns.sh`; `opencode_hit_rate_limit` classifies through the table | One pattern table; a bare 429 is not the wall |
| 1 | `.github/scripts/run_agent_task.sh` | `turn_hit_free_limit` classifies through the table | Same |
| 1 | `.github/scripts/rift_events.sh`, `rift_patterns.sh`, `rift_doctor.sh`, `.github/workflows/rift-bars.yml`, `scripts/cold_start_bar.sh` (new) | RIFT-authored, MIT | Events, the pattern table, `rift doctor`, the cold-start bar and its workflow |
