# Baseline — phases 0 and 1

Every number names the run or the receipt it came from. **[O]** means read from a file kept
in this repository; **[D]** means computed from observed values, with the method stated;
**[N]** means read on the machine at the time and not kept as a file. Nothing here is a guess.

**Part 1 (below) is phase 0:** the runtime is the upstream template byte for byte (`c909c57e`);
the only non-default setting in any run is named in its row. **Part 2 (further down) is
phase 1**, where the template's scripts change; every change is listed in
[`runtime-provenance.md`](runtime-provenance.md).

Receipts live under `receipts/phase-0/`: `github/run-<id>/` for GitHub runs,
`sandbox/run-<n>/` for sandbox runs, plus `sandbox/install.log`, `sandbox/install-warm.log`
and `sandbox/egress.json.redacted` (a snapshot taken after run 4, with the gateway URL
removed; `egress.json` holds a loopback proxy URL with a password and is never copied
whole).

## Environments

| | GitHub runner | Sandbox |
|---|---|---|
| Machine | GitHub-hosted `ubuntu-latest` | 2 vCPU, 8 GB, Debian 13, no sudo |
| Egress | runner IP, direct until rotation | shared IP `8.212.10.159` (HK) direct, then WARP exits |
| Runs | `52984100967` (25 calls), `52991386476` (150 calls), `52994357511` (agent task) | runs 1, 2, 3 (builder), 4 (round-1 judge) and 5 (round-2 judge, stopped) |

## Install (`install_wazi_cli.sh`)

| Measure | GitHub | Sandbox | Source |
|---|---|---|---|
| Cold install, wall time | 14 s [O] | 12.4 s [O] | run `52984100967` step; `sandbox/install.log` |
| Warm install (cache hit), wall time | 3.0 s [O] | 0.40 s [O] | run `52991386476` step; `sandbox/install-warm.log` |
| Cache restore step before a warm install | 14 s [O] | n/a | run `52991386476` steps |
| SHA-256 gate | OK [O] | OK [O] | logs |
| Patches applied / Windows paths remaining | 10 / 0 [O] | 10 / 0 [O] | `sandbox/install.log` |
| Version gate | `opencode v3.0.0` [O] | `opencode v3.0.0` [O] | `sandbox/install.log` |
| Installed size | not measured | 778 MB [N] | `du -sh ~/wazi/app`, run once; the round-2 judge's `cold-install.log` in `run-5-judge/` records 780 MB from a clean install |

## App start (`start_wazi_app.sh start`)

| Measure | GitHub | Sandbox | Source |
|---|---|---|---|
| Cold start, 25-call run: launch → probe passed | 14 s, pass 1 [O] | 12.9 s, pass 1 [O] | run step; `sandbox/run-1/sandbox-smoke.log` |
| Cold start, 150-call run | 76 s: pass 1 hit the free-tier wall, the app rotated, the script bounced, pass 2 passed [O] | not repeated | `github/run-52991386476-calls150/github-smoke.log` |
| Warm start (app already running) → probe passed | not measured | 3.5 s, pass 1 [O] | `sandbox/run-2/sandbox-smoke.log` line 5 (`real 0m3.476s`) |
| Egress at start | `routing=True autoRotate=True` [O] | same [O] | logs |

The brief's "first probe may need the built-in bounce" happened once, on GitHub in the
150-call run, and `do_start`'s three-pass design recovered it on pass 2.

## Quota smoke (`wazi_quota_smoke.sh`, `deepseek-v4.1-flash-free#high`)

"Wall hits" counts calls that printed the free-tier message. "Healed" is the script's own
count: the wall hit, the heal verified, the same call answered.

| Run | Environment | Calls | ok | healed | failed | Wall hits | Rotations during run | Exit used for most calls | Elapsed | Script | Recount |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `52984100967` | GitHub, 25 calls | 25 | 25 | 0 | 0 | 0 | 0 → 0 | direct | 74 s [O] | PASS | PASS [O] |
| run 3 | sandbox, 25 calls, `WAZI_ROTATION_WAIT_S=900` | 25 | 25 | 0 | 0 | 0 | 9 → 9 | one WARP exit | 83 s [O] | PASS | PASS [O] |
| `52991386476` | GitHub, 150 calls | 150 | 147 | 1 | 2 | 3 | 2 → 8 | see below | 885 s [O] | FAIL | FAIL, calls 93 and 139 [O] |
| run 1 | sandbox, 25 calls, defaults | 25 | 22 | 2 | 1 | 3 | 0 → 6 | see below | 462 s [O] | FAIL | FAIL, call 18 [O] |
| run 2 | sandbox, 25 calls, defaults | 25 | 23 | 0 | 2 | 1 | 6 → 8 | — | 483 s [O] | FAIL | FAIL, calls 15 and 16 [O] |
| run 4 (judge, round 1) | sandbox, 25 calls, defaults | 25 | 24 | 0 | 1 | 1 | 9 → 10 | — | 512 s [O] | FAIL | FAIL, call 7 [O] |
| run 5 (judge, round 2) | sandbox, 25 calls, defaults, stopped by hand after 12 calls | 12 | 5 | 0 | 7 | 2 | 10 → 1 (rolling window) | — | about 22 min [O] | no summary (stopped) | UNVERIFIED (no summary); 8 of 13 call files lack their marker (call 13 was cut off mid-call) [O] |

Each recount is `python3 scripts/smoke_evidence.py <receipt> --archived`; the receipt's
`evidence-verdict.json` holds the result. The "Rotations during run" column is the script's
own reading of `rotations[]` in `egress.json`, which the app keeps as a rolling window of
roughly the last hour; a count that falls during a run (sandbox run 5 would have read
"10 -> 1") means old entries expired, not that a rotation was undone. `history[]` keeps
every exit and is the better count; the phase-1 event stream will use it.

**Window size on a fresh IP [D].** GitHub run `52991386476` answered calls 1–47 on the
runner's own IP, then call 48 hit the wall [O]. That is ~47 calls for the `#high` variant,
below the ~100 the brief quotes for lighter calls. After the heal, calls 49–92 answered on
one WARP exit (44 calls) before call 93 hit the wall again [O].

**Per-call cadence [D].** GitHub, 25 calls: 74 s / 25 = 3.0 s per call. Sandbox, warm and
direct: run 2's calls 1–14 finished between 22:52:31 and 22:53:09 [N] (output-file mtimes
in the live folder, read once and not kept) = 38 s / 13 intervals = 2.9 s per call.

**Exit IPs per run [O].** The script's `exit_ips_seen` line is the app's cumulative
history, not the run's own exits, so it is not used here. Per run, from the `[wazi-app]`
log lines: run 3 used one exit (`2a09:bac5:3981:2e1e::498:40`, WARP WireGuard) for all 25
calls. Run 1's heals landed on `104.28.215.68` (MASQUE) for calls 2–16 and on
`8.212.10.159` (Direct, the sandbox's own IP) for call 17; its third heal ended on
`2a09:bac5:3982:2e1e::498:23` (WireGuard). The 150-call GitHub run rotated through six
exits: two IPv4 MASQUE and four IPv6 WireGuard or MASQUE addresses
(`github/run-52991386476-calls150/summary.txt`, `exit_ips_seen`).

## Heal timing

**GitHub, measured [O].** The kept log `github/run-52991386476-calls150/github-smoke.log`
carries a timestamp on every line:

| Call | Wall hit | Heal ended | Seconds | Outcome |
|---|---|---|---|---|
| 48 | 15:36:52.69Z (line 66) | 15:37:48.08Z (line 71) | 55 | healed: rotation, bounce, probe passed, same call answered |
| 93 | 15:41:00.90Z (line 116) | 15:42:54.65Z (line 122) | 114 | failed: probe exit 1 with empty output after the bounce (F1) |
| 139 | 15:45:56.58Z (line 168) | 15:47:53.01Z (line 174) | 116 | failed: same signature (F1) |

**Sandbox, derived [D].** The sandbox logs carry no per-line timestamps. For run 1 the
app's rotation timestamps are in `sandbox/egress.json.redacted` (`rotations[]`, epoch ms)
[O] and the smoke started at 22:44:06 +08:00 [O] (`run-1/sandbox-smoke.log`): rotations
at +108, +151, +257, +285, +333 and +438 s. Heal 1 (call 1) was verified after the
rotation at +151 s; heal 2 (call 17) 28 s after the rotation at +257 s. Rotations 1 and 2
both landed on `104.28.215.68` with `ok: true` [O]; why the app rotated twice to the same
exit is not known. Exact per-heal wall time in the sandbox is **not known**; the phase-1
event stream exists to make it an observation.

## Upstream claim versus this fork

The template's own documentation reports a 150-call hammer that ended `PASS — 150/150, 0
failed (147 direct + 3 post-heal)` with heals of about 50 s each (`docs/02-QUOTA-MODEL.md`,
lines 59 and 64), and `BRIEF.md` section 2.4 asks phase 0 to reproduce it. It did not
reproduce on 2026-12-31:

| | Upstream report | This fork, run `52991386476` |
|---|---|---|
| Calls answered | 150 of 150 | 148 of 150 (147 on first try, 1 healed) |
| Wall hits healed | 3 of 3 | 1 of 3 |
| Verdict | PASS | FAIL |
| Heal time | about 50 s each | 55 s for the heal that worked; 114 s and 116 s for the two that failed |

The two failed heals both show finding F1 below. Whether upstream's run met a friendlier
exit pool or an earlier app build is not known from the files here; the run is kept in full
under `github/run-52991386476-calls150/` for anyone who wants to look.

## Findings about the template under load

Each has the signature that identifies it. None is fixed in phase 0, which changes no
template file; all are phase-1 work items (`.100x/decisions.tsv`, the `pivot` row). Phase
1's disposition of each is in part 2, under *Findings, after phase 1*.

| # | Finding | Signature | Seen in |
|---|---|---|---|
| F1 | `do_heal` bounces once and probes once. When the post-bounce probe fails for a non-quota reason, the heal returns failure and the call is marked FAILED; there is no second probe, unlike `do_start`'s three passes. | `[wazi-app] probe failed (exit 1); last lines:` followed by nothing, then `heal completed but the probe did not pass (verdict=3)` | GitHub `52991386476` calls 93 and 139; sandbox run 1 call 18; run 2 call 15. Four of the seven post-bounce heal probes across both environments failed with this signature (the eighth heal, sandbox run 4, failed differently: F4). |
| F2 | A non-quota transient on the call right after a rotation is not retried: only the free-limit verdict triggers a heal. | `ERR_PROXY_TUNNEL: Proxy refused to open a tunnel: 502 Bad Gateway` → `FAILED (verdict=3)` | sandbox run 2 call 16 |
| F3 | After a bounce with every candidate burned, the loopback gateway (`:13430`) resets connections (`http_code 000` in 2 ms [O]) while the engine's own port still answers, so `wait_for_service` passes and every engine request then fails. The app logs `egress health rotation fell back to usage reset without starting { status: 'missing' }`. | gateway `000`; engine probes timing out at 120 s [O] | manual bounce in the sandbox at 23:02; recovered by itself at 23:14:18 (about 12 min) |
| F4 | The default rotation wait (`WAZI_ROTATION_WAIT_S=240`) can be shorter than the app's time to a fresh exit under heavy burn, so `do_heal` gives up waiting and bounces into F3. | `no new egress rotation observed within 240s`, then a probe that times out (`exit 124`) | sandbox run 4 call 7 |
| F6 | F4 then F3 inside the smoke itself: one heal that times out waiting for a rotation bounces the app into a state where the gateway refuses tunnels, and every later call then fails at 90–180 s each. Nothing stops the run; Ctrl-C is the only stop. | `no new egress rotation observed within 240s`, `probe failed (exit 124)`, then call after call with `ERR_PROXY_TUNNEL … 502 Bad Gateway` | sandbox run 5: calls 7, 8, 9, 10 and 12 after call 6's failed heal (runs 1, 2 and 4 did not reach it: each had one or two failed calls and the rest answered) |
| F5 | Nothing stops two smokes from writing the same evidence folder, and an interrupted run leaves the previous run's `summary.txt` beside new call files. | a summary older than the call files beside it | found by the round-1 judge; the verifier now refuses it (`--archived` opts out for copies) |

**Cost of a failed call under exhaustion [D].** Sandbox run 4 spent 512 s on 25 calls of
which 24 answered at about 2.9 s each, so its one failed call cost about 440 s: a 240 s
rotation wait, a 120 s probe timeout and a bounce. In run 5 the cascade set in: after the
first failed heal, each later call took 90–98 s to fail [O] (`run-5-judge/README-run.log`).
Had that run continued, its 25 calls would have taken about 45 minutes; a 150-call run in
that state would run for hours, past the smoke workflow's 90-minute timeout, and the script
has no stop after repeated failures. Default-setting sandbox runs: 0 of 4 green.

**What the engine did right, in the same runs.** On GitHub the heal completed once inside
the 150-call run (call 48: rotation, bounce, probe passed, same call answered) and 44 more
calls followed on the new exit. In sandbox run 1 two heals completed (calls 1 and 17).
`do_start` recovered a wall hit on its second pass (GitHub, 150-call run). After the
broken-gateway state the app's own watchdog found a fresh exit with no intervention (F3).
On a fresh runner IP and on a fresh WARP exit, every call answered (the two PASS runs).

## Agent task workflow (`wazi-agent-task.yml`)

Dispatched once from this repository so that the second template workflow is exercised,
with `task_file=tasks/example-task.md`, `turns=1`, `budget_minutes=5` (run `52994357511`):
1 of 1 turn answered in 129 s, 18 tool uses, no wall hit, verdict PASS [O]
(`github/run-52994357511-agent-task/summary.txt`). The default six-turn configuration was
not run.

## What this baseline does not cover

- A run that ends PASS **and** contains a heal. The two PASS runs never hit the wall;
  every run with two or more wall hits ended FAIL because of F1.
- Exact per-heal wall time in the sandbox (the GitHub heal times above are measured from
  the kept log; the sandbox ones are derived).
- Any RIFT code of its own beyond the evidence verifier: the bridge, relay and mobile app
  are later phases.

---

# Part 2 — phase 1

Phase 1 changes the template's scripts (the list is
[`runtime-provenance.md`](runtime-provenance.md)) and adds RIFT's own files: an event log,
its validator, a pattern table, `rift doctor`, a cold-start bar, and checks that run the
real scripts against a scripted fake engine and fake app. Receipts live under
`receipts/phase-1/`: `github/run-53088972289-f7/` (the run that found F7),
`github/hammer/run-<id>/` (the 150-call gate runs), `sandbox/hammer/` and
`sandbox/hammer-final/`, and `100x/`.

## Quota smoke, 150 calls, `deepseek-v4.1-flash-free#high`

| Run | Code | Calls | ok | healed | failed | Wall hits at call | Rotations | Elapsed | Verdict | Recount [O] |
|---|---|---|---|---|---|---|---|---|---|---|
| GitHub `53088972289` | before the F7 fix | 150 | 145 | 4 | **1** | 40, 41, 63, 93, 141 | 0 → 9 | 741 s | FAIL | call 40 lost: the rotated-to exit was already at the wall (F7) |
| GitHub `53096405162` | `79d426f` | 150 | 147 | 3 | **0** | 39, 86, 127 | 0 → 6 | 524 s | **PASS** | PASS: every call answered with its own marker |
| GitHub `53102642410` | `2b863b5` | 150 | 146 | 4 | **0** | 39, 41, 89, 137 | 0 → 8 | 1139 s | **PASS** | PASS: every call answered with its own marker |
| GitHub `53124736103` | `2ea4489` (the shipped smoke script, before the wait was lengthened) | 79 attempted (stopped) | 74 | 2 | **3** | 40, 54, 78 (call 79 failed without the wall) | 0 → 4 | 1528 s | FAIL | stopped by the rule; two heals timed out at 240 s with no rotation, and the rotation for call 40 landed at 250 s |
| GitHub `53129260847` | `bb89cb7` (rotation wait 600 s, one heal per call) | 150 | 143 | 5 | **2** | 39, 59, 85, 117, 136, 137, 138 | 0 → 6 | about 22 min | FAIL | 148 of 150: call 136 met three exits already at the wall in a row, call 137 saw no rotation for 600 s, call 138 healed 25 s later |
| GitHub `53132322456` | `b934289` (**the shipped code**: rotation wait 600 s, two heals per call) | 150 | 147 | 3 | **0** | 43, 100, 137 | 0 → 6 | 608 s | **PASS** | PASS: every call answered with its own marker; 3 heals of 36.8, 39.4 and 43.9 s |
| sandbox `hammer/` | before the F7 fix | 150 | 146 | 4 | **0** | 43, 46, 85, 128 | 4 → 12 | 786 s | **PASS** | PASS |
| sandbox `hammer-final/` | before the rotation-detection fix | 44 attempted (stopped) | 40 | 1 | **3** | 1, 42, 43, 44 | 12 → 3 | 1218 s | FAIL | stopped by the rule after three failures in a row |
| sandbox `hammer-final-2/` | `d7257c0` (final code) | 48 attempted (stopped) | 45 | 0 | **3** | 46, 47 (call 48 failed without the wall) | 2 → 3 | about 21 min | FAIL | stopped by the rule after three failures in a row; the app held 16, then 18 exits as burned |

A plain `workflow_dispatch` of the smoke workflow runs 25 calls, which never reaches the
wall (about 38–47 calls per exit); run `53095199922` is such a run and is not a gate.

**The sandbox's final run is an exhausted exit pool, stated by the app itself.** After
about 450 calls on this shared-IP machine during phase 1, the app's ledger
(`egress.json`, read, never written) held 14 exits burned for the free tier until about
18 hours later, and the app had fallen back to the direct route, which the same IP had
used up. Each of the last three heals waited the full 240 s with no rotation to move to,
bounced anyway, and the probe answered with the wall; the run then stopped. The 150/150
sandbox PASS is from the phase's code before the F7 change; the F7 change is proven on the
fakes (scenario S9) and on GitHub. Re-running the sandbox gate needs a fresh exit pool:
a new sandbox, or this one after the burned exits expire.

## Heal timing, read from `events.jsonl` [O]

| Run | Heal for call | Seconds | Rotation wait | Gateway wait after the bounce | Outcome |
|---|---|---|---|---|---|
| GitHub `53096405162` | 39 | 38.3 | 10 s (observed) | 16 s | verified, first probe |
| GitHub `53096405162` | 86 | 40.8 | 10 s | 20 s | verified, first probe |
| GitHub `53096405162` | 127 | 54.9 | 10 s | 34 s | verified, first probe |
| GitHub `53102642410` | 39 | 159.9 | 30 s | 60 s, timed out | verified: the probe waited 61 s for the gateway, then answered |
| GitHub `53102642410` | 41 | 57.9 | 25 s | 20 s | verified, first probe |
| GitHub `53102642410` | 89 | 318.1 | 130 s | 60 s, timed out | verified on the **second** probe (the first ran 88 s and did not answer) |
| GitHub `53102642410` | 137 | 215.8 | 20 s | 60 s, timed out | verified on the **second** probe (the first hit the 120 s probe timeout) |
| GitHub `53088972289` | 40 | 36.3 | 10 s | 16 s | **failed**: the exit already answered with the wall (F7) |
| GitHub `53088972289` | 41 | 163.2 | 25 s | 60 s, timed out | verified: the probe itself answered after 70 s |
| GitHub `53088972289` | 63, 93, 141 | 47.8, 43.5, 49.7 | 15, 10, 10 s | 22, 22, 28 s | verified, first probe |
| sandbox `hammer/` | 43 | 169.4 | | | verified on the direct route, the window of this IP having reopened |
| sandbox `hammer/` | 46, 85, 128 | 42.6, 48.9, 59.0 | | | verified, first probe |
| sandbox `hammer-final/` | 1 | 328.4 | 240 s, **timed out although a rotation landed at 112 s** | | verified by the fallback bounce |
| sandbox `hammer-final/` | 42, 43, 44 | 250.8, 250.8, 250.9 | 240 s each, no rotation (pool exhausted) | | failed |
| sandbox `hammer-final-2/` | 46 | 334.2 | 240 s, no rotation | 50 s | failed: the direct exit answered with the wall (16 burned exits) |
| sandbox `hammer-final-2/` | 47 | 506.3 | 70 s | 60 s, timed out | failed: three probes, two at the 120 s probe timeout, none answered (18 burned exits) |

What the timings show:

- After a bounce the engine's port answers at about 8 s but the gateway carries traffic
  only at 14–34 s later; waiting for the gateway made every GitHub heal pass on its first
  probe. The probe, not the gateway check, decides: one heal verified after the gateway
  check had timed out.
- The exit IP the app reports changes within one rotation (MASQUE and WireGuard, IPv4 and
  IPv6): it is logged and never used to decide.
- The app's `rotations[]` is a rolling one-hour window. On a long-lived machine its length
  can fall while a heal waits, which hid a rotation in the sandbox (12 → 1 with a rotation
  112 s into the wait). Since `2b863b5` a rotation is detected by the newest time in the
  cumulative `history[]`, and the ledger is read once more when the wait ends.
- A burned stretch on a runner can outlast one heal: in `53129260847` call 136 met three
  walled exits in a row and call 137 no rotation for 600 s, and the pool recovered 25 s
  later. Since `b934289` a call gets a second heal (`WAZI_SMOKE_HEAL_TRIES`, 2) before it
  is failed; `53132322456` passed 150 of 150 on that code without needing it.
- The template's 240 s rotation wait is too short for a runner whose app takes a few
  minutes to find an exit: in `53124736103` the rotation for call 40 landed at 250 s, 11 s
  after the heal gave up; the bounce that followed landed on the burned exit and the call
  was lost. The default is 600 s since the next commit.
- On a runner where the gateway is slow to come up (`53102642410`: more than 60 s after
  three of four bounces) the heal is as long as the probe needs, and the probe retry is
  what saves the call: two of four heals verified on the second probe, the case the
  template lost (F1). Heals on that runner took 58–318 s; on `53096405162`, 38–55 s.
- An average answered call takes 2.5 s on GitHub (max 9.7 s) [O, `events.jsonl` of
  `53096405162`].

## Findings, after phase 1

| # | Phase-0 finding | After phase 1 | Proven by |
|---|---|---|---|
| F1 | the heal probes once after a bounce and gives up | fixed: up to `WAZI_HEAL_PROBE_TRIES` (3) probes | GitHub `53102642410` (two heals verified on the second probe); `test_heal.sh` S2–S4; seeds `heal-gives-up`, `heal-false-success` |
| F2 | a transient non-quota failure is not retried | fixed: one retry of the same call | `test_smoke_harness.sh` H3; seed `harness-no-transient-retry` |
| F3 | the gateway resets connections while the engine port answers | mitigated: the gateway wait before every probe; the probe decides | `test_heal.sh` S2; seed `heal-no-gateway-wait`; GitHub heals above |
| F4 | the 240 s rotation wait can be shorter than the app needs | the default wait is 600 s; the fallback bounce is retried, a rotated-to walled exit no longer ends the heal, and a rotation is detected by time. Still a fixed number | GitHub `53124736103` (a rotation at 250 s lost by a 240 s wait); `hammer-final` (fallback bounce verified call 1); `test_heal.sh` S6, S9, S13 |
| F5 | two runs share one evidence folder; a stale summary sits beside new files | fixed: a lock per folder; the previous run's files are archived | `test_smoke_harness.sh` H5, H6; seeds `harness-no-lock`, `harness-no-archive` |
| F6 | nothing stops a run that keeps failing | fixed: stop after `WAZI_SMOKE_MAX_FAILS` (3) failures in a row | `hammer-final` stopped at call 44; H4; seed `harness-no-stop-rule` |
| F7 | (new, phase 1) a rotated-to exit can already be at the wall | fixed: up to `WAZI_HEAL_MAX_EXITS` (3) exits, each given-up exit recorded; a call gets a second heal when the first ends on walled exits | GitHub `53088972289` (found), `53129260847` (three walled exits in a row, live); S9, S10, H8, H9; seeds `heal-one-exit`, `heal-reexit-without-rotation`, `harness-one-heal-per-call` |
| F8 | (new, phase 1) the rolling rotation count can shrink and hide a rotation | fixed: detection by the newest rotation time; a final read after the wait | `hammer-final`; S13; seed `rotation-by-count` |
| F9 | (new, phase 1) event lines were stamped after their slow field reads, so `seconds` disagreed with the timestamps by 0.9 s on GitHub | fixed: fields first, stamp last; shell-only time arithmetic | S11, S12; seeds `heal-t0-before-begin-stamp`, `events-stamp-after-reads` |

## Checks

| Check | Runs | Expectations / cases | Seeded defects that make it fail |
|---|---|---|---|
| `verify/test_heal.sh` | the real `start_wazi_app.sh` and the unmodified upstream template on a fake machine | 78 | 10 |
| `verify/test_smoke_harness.sh` | the real `wazi_quota_smoke.sh` on the fake machine | 52 | 6 |
| `verify/test_patterns.sh` | the pattern table, the real wall text from a receipt, every consumer | 42 | 7 |
| `verify/test_doctor.sh` | `rift doctor` on planted faults and on `--only` spellings | 30 | 2 |
| `scripts/test_events_evidence.py` | the events validator | 29 tests | 6 |
| `verify/heal_model.py` | the heal as a model: every answer sequence up to nine probes against every rotation pattern up to three exits, exhaustive | 413,336 runs | 5 |
| `verify/properties_evidence.py` | the evidence verifier's model, exhaustive | 27,864 states | 7 |

The last column counts the defects by the check that goes red, 43 in all. Every seeded defect
is planted in a throwaway copy of one file and the failing output is kept under `verify/red/`; `python3 -I scripts/seed_red.py` re-creates all of them and
refuses to continue if a check stays green with its defect in place.

`.github/workflows/ci.yml` runs these checks on a GitHub runner on every push. The
heal check failed there three times on 2027-01-01 while it passed in the sandbox each
time: runs `53140036350` and `53148056748` stopped scenario S10 after one exit (no
rotation seen in the 20 s wait) and `53146244727` failed in the same step. The fake
app's rotation watcher handled one trigger per app launch and then stopped; a repeated
S9-to-S10 experiment showed that such a watcher leaves a running app that ignores every
later trigger until the next bounce. Whether that was the runner's cause is not known.
Since `bf66a68` the watcher lives as long as the app, and the runner passed the check
in runs `53152463040` (twice) and `53154732725`. The check keeps each run's script text,
events, engine calls, ledger, processes and trigger files, and prints the last six when
an expectation fails on CI.

Regenerating the planted defects on `bf66a68` found one that survived:
`heal-reexit-without-rotation` left the heal check green, because the second rotation
of scenario S9 landed up to half a second after the engine's wall answer, so whether
the heal met it on the walled exit or only after moving on was timing. Since `ad178ff`
the fake engine answers a wall only after the rotation it triggers is in the ledger.

## Cold-start bar

The bar (BRIEF.md section 7) is the bare `opencode` CLI on the same runner, with the
ceilings warm total < 20 s, first token < 8 s and engine stage < 5 s warm.
`scripts/cold_start_bar.sh` measures both and applies the ceilings; the workflow
`.github/workflows/rift-bars.yml` runs it for every `phase-*` tag and on demand, and
uploads the receipt. The engine CLI prints an answer in one block, so "first token" is
the arrival of that block for a short prompt; the receipt says so.

Measured in the sandbox on 2027-01-01 [O, `receipts/phase-1/cold-start/sandbox/`], with
the bare CLI started by setting the background service's `service.json` aside:

| Path | Calls answered | Answer, max / avg | Cold start | Engine stage warm | Bar |
|---|---|---|---|---|---|
| bare `opencode` CLI, direct route | 4 of 5 | 4.4 s / 3.4 s | not measured | not measured | |
| RIFT attached (app started by `start_wazi_app.sh`) | 5 of 5 | 3.1 s / 2.7 s | 45.8 s | 3.3 s | PASS: warm total < 20 s, first token < 8 s, engine stage < 5 s |

The bare CLI's first call did not answer on the sandbox's shared IP. **The receipt from a
GitHub runner does not exist yet**: the workflow runs for the first time on the `phase-1`
tag, and until then these sandbox numbers are the only ones.

## Doctor bar

The named reference is `flutter doctor -v`, the example on
<https://docs.flutter.dev/resources/bug-reports>. A fresh-context critic compared the
two outputs with labels removed; its verdict and the gap it named are in
`receipts/phase-1/100x/doctor-critic.md`.

## What phase 1 does not cover

- A 150-call sandbox PASS on the final commit: the sandbox's exit pool was exhausted
  (above). The final commit's 150-call proof is the GitHub run.
- A call that meets three walled exits in a row and is then recovered by the
  second heal, on the real app: the three walled exits were met once on a runner
  (`53129260847`, call 136, lost); the second-heal recovery is proven on the fakes
  only (`test_smoke_harness.sh` H9).
- The agent-task workflow was not re-run in phase 1; its wall detection now goes through
  the pattern table, checked by `test_patterns.sh`, not by a live run.
- A cold-start receipt on a release tag, until the `phase-1` tag's workflow run; the
  sandbox numbers above are the only ones so far.
- The doctor critic's second round was blind as to our output but not as to the reference,
  whose every line names its own tool; the gap it named (the egress line's width) was
  fixed after it.

