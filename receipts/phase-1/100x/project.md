# rift — phase 1: quota-engine harness and observability

## Brief
The owner's words for this phase, from `BRIEF.md`:

```
### Phase 1 — Quota-engine harness & observability (2–3 d, ~90% reuse)
Structured JSON events around the existing lifecycle (app/service/egress/probe/heal transitions → `events.jsonl`, sourced from `egress.json` + service state + probe results). Centralize the free-limit regexes into one pattern table (upstream wording drift lands there — see template docs/05 symptom A8). Build `rift doctor`: status + live probe + patch-check + staged-copy hash check, CI-gateable exit codes.
**E2E gate:** the 150-call hammer (battle-tested number) — expect ≥1 mid-run rotation and full recovery, 150/150 with heals documented; plus seeded red: corrupt the staged CLI → doctor must catch and repair.
**Exit:** hammer green with events.jsonl complete; doctor red-test green.

Reuse rows this phase touches (BRIEF.md section 3):
R1 ... `start_wazi_app.sh` verbatim | None until Phase 1, then add a JSON-events emitter wrapper (byte-compatible)
R3 ... Wrap as heal module; centralize regexes into one pattern table
R5 ... Generalize into the e2e harness
R7 ... `usage_probe.rs`/`auto.rs`/`free_limit.rs` as reference

Free-limit regex families to centralize (BRIEF.md section 8): `free usage limit | provider.free-limit | FreeUsageLimitError | free usage reached | usage limit reached | daily free limit | free limit reached | quota exhausted | 429-with-free/quota-context`. Bare 429 is NOT a quota signal. Content-filter markers (`content filter | safety | moderation | contentpolicy | responsibleai`) short-circuit to Unverified BEFORE quota checks.
```

Standing orders that bind this phase: build nothing that can be taken from the source repos; the quota machinery is the core and gets the hardest testing; a phase that cannot pass its e2e gate does not hand off; every template change is one row in `docs/runtime-provenance.md`.

## Goal
Make the quota engine observable and its heal reliable, so that a 150-call run passes with at least one heal inside it and every number in the report can be read back from a file the run wrote. It is a wrapper, a pattern table, a doctor command and a heal fix around the verbatim template; it is not a redesign of the engine, a new egress path, or any part of the bridge, relay or phone.

"Observable" means every transition of the lifecycle (app launched, service alive, egress routing on, probe result, rotation observed, bounce, heal verified or failed) is one JSON line in `events.jsonl` with a timestamp, and the text the scripts already print is unchanged. "Reliable heal" means a probe that fails right after a bounce is retried, and a transient non-quota error on the call after a rotation is retried once, before any call is marked failed. "Byte-compatible" means the stdout and stderr of `start_wazi_app.sh` on a scripted run are identical to the template's at `c909c57e`.

## Read first
- `BRIEF.md` — section 3 rows R1, R3, R5, R7; section 6 phase 1; section 7 cold-start bar; section 8 patterns and timers.
- `docs/baseline.md` — findings F1 to F6 with signatures; the 150-call run that ended 148/150; heal times 55 s, 114 s, 116 s.
- `receipts/phase-0/github/run-52991386476-calls150/github-smoke.log` — the red evidence for the heal fix, with a timestamp on every line.
- `.github/scripts/start_wazi_app.sh`, `wazi_quota_smoke.sh`, `factory_common.sh`, `run_agent_task.sh` — the runtime being wrapped; read in full.
- `docs/05-TROUBLESHOOTING.md` — symptom A8 (wording drift lands in three scripts today).
- `docs/02-QUOTA-MODEL.md` — upstream's 150/150 claim (lines 59 and 64).
- Wazi Code v4 source: `crates/wazi-egress/src/usage_probe.rs`, `free_limit.rs`, `auto.rs` — the reference for the pattern families and the heal state machine. The clone at `sources/Wazi-Code` is the 0.9-era main; the v4 source is a release asset (BRIEF.md section 2.2) and is fetched in the core stage.
- `scripts/smoke_evidence.py`, `verify/properties_evidence.py`, `scripts/seed_red.py` — phase 0's verifier, model and red seeding; this phase extends them.
- `~/.zcode/skills/100x` and `~/.zcode/skills/gauntlet-loop/SKILL.md` — the working method: staged build with receipts; a named, fetchable, comparable bar with a fresh-context critic.

## Rules
- Wrap, never rewrite: a template script keeps its text output byte for byte and gains events and retries through small, listed edits. It stops where an edit would change what the upstream workflows parse, and then the edit goes in a RIFT script beside the template instead.
- One table for the wall: every script that recognises the free-tier limit reads the same pattern table, and the content-filter check runs before the quota check. It stops at the engine's own detection inside the Wazi app, which RIFT does not touch.
- A heal is only verified by a live answer: `heal verified` is printed after a probe that returned the marker, never after a bounce or a rotation alone. It stops at the probe budget (`WAZI_HEAL_PROBE_TRIES`), after which the heal is reported failed with the verdicts seen.
- A check that has never failed proves nothing: every new check is shown red on a planted defect in a throwaway copy, after the clean copy passes. It stops at the throwaway copy; the project tree is never seeded.
- Evidence is read back from files: a number in a report names the file it came from, and a heal duration comes from `events.jsonl`, not from a derivation. It stops at numbers the run did not record, which are then labelled as not kept.
- One runner, one workload: the app runs once per environment under its concurrency group. It stops at a second instance, which is refused.

## Riskiest unknown
Does retrying the post-bounce probe make the 150-call hammer pass with a heal inside it, or is the post-bounce failure a readiness gap that no number of immediate retries can bridge? The first try answers: (1) after a bounce, does the engine answer on the second or third probe within a few seconds, with the gateway already carrying traffic, or does every probe fail until the app has been up for some longer time? (2) does the same retry behaviour hold on a GitHub runner and in the sandbox? (3) do the event timestamps give a heal duration that matches the log line to the second? When (1) is "only after a longer wait" the fix is a readiness wait on the gateway, not a retry count, and the model must say so; when (2) is no the environments differ and the knob stays per environment; when (3) is no the event placement is wrong and moves.

## Asks
- [x] 1. Events around the lifecycle. Evidence: `events.jsonl` from a live run holds one line per transition with `ts`, `event` and fields; every line validates against the schema in `docs/events.md`; the stdout of `start_wazi_app.sh` on a scripted run is byte-identical to the template's at `c909c57e`.
   - Closed: `events.jsonl` in every receipt validates (`scripts/events_evidence.py`, PASS on GitHub `53102642410` and on the sandbox runs); `verify/test_heal.sh` S1 shows stdout and stderr byte-identical to the template on a scripted run (71 expectations). Deviation: the events file defaults to `/tmp/wazi-smoke/events.jsonl`, beside the call files, so the unchanged upstream workflow uploads it.
- [x] 2. Heal retries (findings F1 and F2). Evidence: the heal model in `verify/heal_model.py` visits every state of a scripted engine and every property holds, with a red run per property in `verify/red/`; a live heal in the hammer shows a retried probe in `events.jsonl`.
   - Closed after review round 1: `verify/heal_model.py` visits every answer sequence up to nine probes against every rotation pattern up to three exits (413,336 runs) and checks six properties, each with a seeded defect; the nine scripted scenarios replay with the real script's result. In addition, 71 scripted scenarios that run the real `start_wazi_app.sh` on a fake engine and app (`verify/test_heal.sh`), each rule with a seeded defect that makes the check fail (`verify/red/heal-*.txt`). The live evidence asked for exists: GitHub `53102642410` shows two heals whose first probe did not answer and whose second did (`events.jsonl`). A further fix came from the sandbox runs: a rotation is detected by its time, not by the rolling window's length (scenario S13).
- [x] 3. One pattern table. Evidence: `rift_patterns.sh` is the only place the free-limit and content-filter regexes are written; `wazi_quota_smoke.sh`, `run_agent_task.sh` and `factory_common.sh` source it; a coverage test matches every marker family the Wazi v4 source names and rejects a bare 429 and a content-filter reply.
   - Closed: `rift_patterns.sh` is the only place the regexes are written; the smoke, the lifecycle probe, `run_agent_task.sh` and `factory_common.sh` classify through it (`verify/test_patterns.sh`, 34 cases, five seeds). Deviation: the coverage test uses the engine's real wall text from a kept receipt and the families BRIEF.md section 8 names, not the Wazi v4 source, because the v4 zip's SHA-256 did not match the brief's pin (decision `pivot` in the decisions log).
- [x] 4. `rift doctor`. Evidence: `rift_doctor.sh` reports app, service, egress, a live probe with its verdict and seconds, the patch state of the installed CLI, and the staged-copy hash; exit 0 when all pass and 1 otherwise, with each failed check named.
   - Closed: `rift_doctor.sh` reports Xvfb, engine, patch, staged copy, shims, app, service, egress, gateway and a live probe with its verdict and seconds; exit 0 or 1 with each failed check named (`receipts/phase-1/doctor/`).
- [x] 5. Doctor red test. Evidence: with the staged copy corrupted in a throwaway home, doctor exits 1 and names the staged copy; with `--repair` it re-stages, re-checks and exits 0; the red and green outputs are kept in `receipts/phase-1/doctor/`.
   - Closed: `receipts/phase-1/doctor/doctor-green-red.txt` keeps the green, red and repair outputs; `verify/test_doctor.sh` (14 expectations) and the seed `doctor-blind-staged-copy` prove the check fails when the hash is not compared.
- [x] 6. Harness hardening (findings F5 and F6). Evidence: the smoke writes to a run-scoped folder under `RIFT_RUN_DIR` (default `/tmp/rift-runs/<utc-stamp>`), refuses to start when the lock is held, and stops after `WAZI_SMOKE_MAX_FAILS` consecutive failures with a summary that says so; tests cover each.
   - Closed with a deviation: the run folder stays `/tmp/wazi-smoke` (the upstream workflow's artifact path, which phase 1 may not change); the lock (one per user, so two runs in any folders cannot drive one app), the archive of an earlier run's files to `RIFT_ARCHIVE_ROOT`, the transient retry and the stop rule are as asked, checked by `verify/test_smoke_harness.sh` (42 expectations, five seeds). The stop rule also ended two real sandbox runs (`hammer-final`, `hammer-final-2`).
- [ ] 7. E2E gate in the sandbox: 150 calls, at least one heal, every call answered. Evidence: `receipts/phase-1/sandbox/hammer/summary.txt` with `calls_failed: 0` and `calls_healed_after_rotation` ≥ 1; `scripts/smoke_evidence.py` recounts PASS; `events.jsonl` complete.
   - Open (review rounds 1 and 2, F1): the 150/150 sandbox PASS is from the phase's code before the F7 change; `receipts/phase-1/sandbox/hammer/summary.txt` shows 146 ok, 4 healed, 0 failed, recounted PASS. Open for the final commit: the app's ledger held 14 to 18 exits as burned and both later sandbox runs stopped by the rule (`hammer-final`, `hammer-final-2`). The final commit's 150-call proof is the GitHub run.
- [x] 8. E2E gate on GitHub: the same 150-call run on a GitHub runner. Evidence: a run on `taniask1988-commits/rift` with conclusion `success`, its artifact kept under `receipts/phase-1/github/`, recounted PASS, with at least one heal.
   - Closed: GitHub `53102642410` on `2b863b5` (the final product code), 150 of 150 answered, 4 heals, conclusion success, artifact under `receipts/phase-1/github/hammer/run-53102642410/`, recounted PASS, events PASS. The run before the fix, `53088972289`, is kept as the evidence for F7.
- [x] 9. Every template change listed. Evidence: `docs/runtime-provenance.md` has one row per changed file for this phase, naming what changed and why.
   - Closed: `docs/runtime-provenance.md` lists every phase-1 change to the template's four scripts and the new RIFT files.
- [x] 10. Gauntlet bar, cold start (the brief's bar). Evidence: in the same runner, bare `opencode` and the RIFT lifecycle are each timed for warm total, first token and engine stage; the numbers are in `docs/baseline.md` with the events or log lines they came from, and against the bar's limits (warm total < 20 s, first token < 8 s, engine stage < 5 s warm).
   - Open: `scripts/cold_start_bar.sh` and `.github/workflows/rift-bars.yml` measure the bar and run for every `phase-*` tag; GitHub lists a workflow only once it is on the default branch, so the first receipt comes from the `phase-1` tag's run and is not in this repository yet. The engine CLI prints an answer in one block, so first token is the answer's arrival.
- [x] 11. Gauntlet bar, doctor (my pick: `flutter doctor`, the `flutter/flutter` repository's `doctor.dart`). Evidence: a fresh-context critic sees the two outputs side by side with labels stripped and says which one tells an operator faster what is wrong and what to do; the loop ends when the critic picks ours, or the report says it did not.
   - Closed, round 1: a fresh-context critic picked our doctor over the `flutter doctor -v` example and named the fix line as our biggest gap; the gap was fixed (`b637993`). Not fully blind: the critic could tell which output was ours from its text. `receipts/phase-1/100x/doctor-critic.md`.
- [x] 12. Docs and receipts. Evidence: `README.md` and `docs/baseline.md` describe the events, the doctor and the heal as they are; `receipts/phase-1/100x/` holds the decisions log, the run record and the judge's findings.
   - Closed: `README.md` and `docs/baseline.md` (part 2) describe the events, the doctor and the heal as they are; `receipts/phase-1/100x/` holds the decisions log, the run record, the seed log and the critic's verdict. The judge's findings are added after the review.

## Scope
In: `.github/scripts/start_wazi_app.sh` (events, heal retries), `.github/scripts/wazi_quota_smoke.sh` (pattern table, retries, run folder, stop rule), `.github/scripts/run_agent_task.sh` and `factory_common.sh` (pattern table), new RIFT files `rift_patterns.sh`, `rift_events.sh`, `rift_doctor.sh`, `scripts/smoke_evidence.py` (events recount), `verify/`, `docs/events.md`, `docs/baseline.md`, `docs/runtime-provenance.md`, `receipts/phase-1/`.
Out: the Wazi app and its egress (the app owns them); the WARP transports; the engine; the bridge daemon, the relay and the phone (later phases); any change to the install script, the patcher, or the two upstream workflows.
Platforms: GitHub-hosted `ubuntu-latest` and this Linux sandbox (2 vCPU, 8 GB, no sudo). Sizes: a hammer is 150 calls of at most 180 s each with at most 3 heal probe tries per heal and a 240 s rotation wait per heal; events are one JSON object per line, under 4 KB each.
The doctor says plainly that it checks the engine and its egress on this machine; it does not test the model's answers beyond one probe and does not look at the network beyond the gateway.

## Test material
The pinned Wazi Code 3.0.0 tarball installed to `~/wazi` (outside the repo). The free model `opencode/deepseek-v4.1-flash-free#high`. A scripted fake engine (`verify/fake_engine.sh`) stands in for the real one in the model and the red tests; it reads a script of verdicts and never touches the network. Real runs write under `/tmp/rift-runs/` and are copied into `receipts/phase-1/` after a scan for credential patterns; `egress.json` is copied only with its gateway URL removed. The Wazi v4 source zip, when fetched, goes to its own empty folder under `/tmp` and is read, never executed.

## Do not
- Never print, commit or upload a provider key, a proxy URL with a password, or a session token.
- Do not start a second app instance in one environment.
- Do not edit any file under `sources/`.
- Do not change the install script, the patcher, or the two upstream workflows in this phase.
- Do not run anything from inside the downloaded v4 source zip; read it only.

## Assumptions
- The doctor bar is `flutter doctor` (`flutter/flutter`, `packages/flutter_tools/lib/src/doctor.dart`), chosen because the brief names none and it is the most copied doctor command; `brew doctor` was the other candidate.
- The gauntlet critic is a fresh-context agent of the only model available here, as in phase 0, and the report says so.
- The events file is JSON Lines, one object per line, written by a bash helper that escapes strings with python3; no new runtime dependency is added.
- The pattern table lives in bash (`rift_patterns.sh`) because every consumer is a bash script; the v4 Rust regexes are the reference for coverage, not code to compile.
- A heal's probe budget is `WAZI_HEAL_PROBE_TRIES` (default 3), matching `do_start`'s three passes.
- The run folder moves from `/tmp/wazi-smoke` to a run-scoped path, and `/tmp/wazi-smoke` becomes a symlink to the latest run so the upstream workflow's artifact path keeps working unchanged.

## Must not break
If a heal reports success while the engine is not serving, or gives up on an engine that would have answered on the next probe, the owner stops trusting the quota engine. Kind: `properties` (the heal state machine on a scripted engine) and `numbers` (the heal durations read from events).

## Properties
- State: a heal is in one of `waiting`, `rotated`, `bouncing`, `probing`, `verified`, `failed`; a probe returns `ok`, `wall` or `other`; the engine after a bounce has a fixed number of cold probes before it answers, `cold` ≥ 0.
- Transition: `heal(cold, wall_after_rotation)` moves waiting → rotated (when a rotation is observed) or waiting → bouncing (on rotation timeout), then bouncing → probing, and probing → probing while probes remain and the verdict is `other`, probing → verified on `ok`, probing → failed when no probe remains or the verdict is `wall`.
- Precondition: a heal starts only when the app is running and a wall was seen; a probe counts only while the app process is alive after the bounce.
- Postcondition: `verified` is reached only after a probe returned `ok`; when `cold` is below the probe budget the heal is `verified`; when `wall_after_rotation` holds the heal is `failed` and never `verified`.
- Invariant: the number of probes per heal is between 1 and the probe budget; `verified` implies the last probe verdict was `ok`.
- Liveness: every heal ends in `verified` or `failed` within the probe budget plus one rotation wait, under the assumption that each probe terminates or times out.

## Moment
The hammer's summary reads `150/150, calls_healed_after_rotation: 2` and the events file shows each heal: wall seen, rotation, bounce, a first probe that failed, a second that answered, 61 seconds.

## Judge focus
- Does a heal in the kept hammer end in `verified` only after a probe that answered, and does any retried probe appear in the events?
- Does the doctor name the corrupted staged copy on a seeded fault and pass the clean machine without a false alarm?
- Does the pattern table reject a bare 429 and a content-filter reply while catching every v4 marker family?
- Is the template's printed text unchanged on a scripted run (`diff` of stdout against the template at `c909c57e`)?
- Can every heal duration in the baseline be recomputed from `events.jsonl` to the second?

## Stack and run
Bash and python3 on the pinned Wazi Code 3.0.0 release. From the repo root on a machine with Xvfb:

```
bash .github/scripts/start_wazi_app.sh
WAZI_SMOKE_CALLS=150 bash .github/scripts/wazi_quota_smoke.sh
bash .github/scripts/rift_doctor.sh
python3 scripts/smoke_evidence.py /tmp/wazi-smoke --archived
```

## Modifiers
none

## Pre-flight
Goal: make the quota engine observable (events.jsonl) and its heal reliable, so a 150-call run passes with a heal inside it.
Asks: 12 (events, heal retries, pattern table, doctor, doctor red test, harness hardening, sandbox hammer, GitHub hammer, provenance, cold-start bar, doctor bar, docs and receipts).
Moment: the hammer reads 150/150 with heals, and the events show each heal: wall, rotation, bounce, a failed probe, a retried probe that answered.
Riskiest unknown: is the post-bounce probe failure bridgeable by retrying within seconds, or only by a longer readiness wait?
Must not break: a heal that reports success while the engine is not serving, or gives up on an engine that would have answered. Kinds properties and numbers.
Number phrases: none. Time: this session.
Review: a fresh-context judge of the only model here (zai/glm-5.4), a labeled self-review; plus a gauntlet critic for the doctor bar.
Assumption: the doctor bar is flutter doctor; the brief names none.
Assumption: events go to /tmp/wazi-smoke/events.jsonl beside the call files, so the upstream workflow uploads them unchanged.
Call 100x-setup to change the judge. Call 100x-continue to pick this run up in another chat.
