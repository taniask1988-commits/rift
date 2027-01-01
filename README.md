# RIFT

**RIFT runs the Wazi Code desktop app headless inside GitHub runners and Linux sandboxes
as a quota engine for AI coding agents, with the plan to make a phone the remote control
for agents running in CI.**

The heart is the **quota engine**: when the free-tier per-IP window trips, the app rotates
to a fresh, probe-verified exit IP and the workload continues, unattended. RIFT does not
rebuild that engine. It runs the real Wazi Code 3.0.0 app under Xvfb, lets it own the
engine and the egress, and orchestrates around it.

> **Status: phase 1 of 7 built on branch `phase-1`, not yet merged or tagged.** Two things
> keep it from being called complete: the 150-call sandbox gate has passed only on the
> phase's earlier code (the app's exit pool in this sandbox is burned; see below), and the
> cold-start bar has run only in the sandbox, not yet on a release tag. Phase 0 is merged
> and tagged (`phase-0`). Phase 1 changes the template's scripts, each change listed in
> [docs/runtime-provenance.md](docs/runtime-provenance.md), and proves the result from raw
> evidence, recounted independently:
>
> - **GitHub runner, 150 calls on the shipped code: 150 of 150 answered, 0 failed, 3 heals**
>   (run `53132322456`; 37–44 s per heal). Two earlier runs of the shipped code on a runner
>   whose exit pool was burned for a while ended 76 of 150 and 148 of 150; they are kept too,
>   and they are why the heal now waits 600 s for a rotation and a call gets a second heal.
>   **Linux sandbox, 150 calls: 150 of 150 answered, 0 failed** earlier in the phase
>   (4 heals); the final code's sandbox runs met an exit pool the app held as burned and
>   stopped by the stop rule (`receipts/phase-1/sandbox/`).
> - **A heal no longer gives up early.** The template probed once after a bounce and failed the
>   call if that probe did not answer (finding F1). The heal now probes up to three times, waits
>   for the egress gateway to carry traffic first, moves on to the next rotation when the exit it
>   rotated to already answers with the wall (finding F7, seen on GitHub: WARP exits are
>   shared), and detects a rotation by its time, not by the length of the app's rolling window
>   (finding F8, seen in the sandbox).
> - **Every lifecycle step is a JSON line** (`docs/events.md`), written beside the call files so
>   the upstream workflow uploads it unchanged, and read back by a validator that recomputes
>   each heal and each run's summary from its events and refuses inconsistencies.
> - **One pattern table** decides what "the free-tier wall" looks like; a bare 429 is not the wall,
>   and a content-filter refusal is classified before any quota check.
> - **`rift doctor`** reports the install, the app, the service, the egress, the gateway and a live
>   probe in one command, with an exit code a CI job can gate on and `--repair` for a stale staged
>   copy.
>
> Each rule is checked on scripted fakes and in a model of the heal that visits every answer
> sequence the budgets allow, and each check was made to fail on a planted defect (43 of them,
> kept under `verify/red/`). The numbers are in [docs/baseline.md](docs/baseline.md). The
> plan for the later phases (bridge daemon, relay server, mobile app) is [BRIEF.md](BRIEF.md).

## What is here

| Path | What it is |
|---|---|
| [`BRIEF.md`](BRIEF.md) | The complete, self-contained build brief: architecture, reuse inventory, phases, quality bars. |
| `.github/scripts/` | The quota-engine runtime from upstream (install, patch, start/bounce/heal, the attached engine call, the multi-turn runner, the quota smoke), with the phase-1 changes listed in the provenance log, plus RIFT's `rift_events.sh`, `rift_patterns.sh` and `rift_doctor.sh`. |
| `.github/workflows/wazi-*.yml` | `Wazi Quota Smoke` (the e2e proof) and `Wazi Agent Task` (autonomous multi-turn runs), unchanged from upstream. |
| `.github/workflows/rift-bars.yml` | RIFT's own gates on a GitHub runner: the cold-start bar against the bare `opencode` CLI, and `rift doctor`. Runs for every `phase-*` tag and on demand. |
| `.github/workflows/ci.yml` | RIFT's own CI on every push: shell syntax, workflow YAML, patcher tests, verifier tests, the property check, and a planted false PASS the verifier must refuse. |
| `scripts/smoke_evidence.py` | Independent recount of a smoke run from its raw evidence. Never trusts the script's own verdict. |
| `scripts/events_evidence.py` | Reads `events.jsonl` back: recomputes every heal from its own events and refuses a line that disagrees with them. |
| `scripts/cold_start_bar.sh` | The cold-start bar: the attached engine against the bare `opencode` CLI on one machine, with its ceilings. |
| `scripts/test_*.py`, `scripts/seed_red.py` | Tests for the two verifiers, and the tool that plants one defect per rule to prove each check can fail. |
| `verify/` | The property ledger, the exhaustive model check, the scripted fake machine (`fake_*.sh`), the heal, harness, pattern and doctor checks, and the kept red runs. |
| [`docs/events.md`](docs/events.md) | The event log: every event, its fields, and how a heal is read back. |
| [`docs/baseline.md`](docs/baseline.md) | Measured baseline numbers per environment, each traceable to a run or receipt. |
| [`docs/runtime-provenance.md`](docs/runtime-provenance.md) | What was taken from upstream, at which commit, and every change since. |
| `docs/01`–`docs/06` | The template's own architecture, quota model, usage, patch notes, troubleshooting and factory patterns. |
| [`docs/runtime-README.md`](docs/runtime-README.md) | The template's own README, unchanged, describing the runtime as its authors ship it. |
| `.githooks/pre-commit` | A credential guard for commits. Enable it once per clone (see below). |
| `receipts/phase-0/`, `receipts/phase-1/` | Evidence: the decisions log, the 100x run record, and every smoke run's raw files, on GitHub and in the sandbox. |

## Run the smoke locally

You need Linux with `git`, `Xvfb`, `curl`, `python3` and about 1 GB of disk, inside a git
checkout of this repository (the install script locates itself with `git rev-parse`).

```bash
git config core.hooksPath .githooks                   # once per clone: enable the credential guard
bash .github/scripts/install_wazi_cli.sh              # download 3.0.0, verify SHA-256, patch, stage
bash .github/scripts/start_wazi_app.sh                # Xvfb + Electron + background service + egress
rm -rf /tmp/wazi-smoke                                # start from an empty evidence folder
WAZI_SMOKE_CALLS=25 bash .github/scripts/wazi_quota_smoke.sh
python3 scripts/smoke_evidence.py /tmp/wazi-smoke     # independent recount; exit 0 = PASS
python3 scripts/events_evidence.py /tmp/wazi-smoke/events.jsonl   # every heal and the run's summary, recomputed from its events
bash .github/scripts/rift_doctor.sh                # install, app, service, egress, gateway, live probe
```

The smoke answers `SMOKE-<n>` 25 times through the app's background service. When a call
hits the free-tier wall, the script waits for the app's rotation, bounces the app so the
engine re-binds, and retries the **same** call. `PASS` means every call eventually
answered. Raw evidence lands in `/tmp/wazi-smoke/` (`summary.txt`, `call_<n>.out` and
`events.jsonl`). In the summary, `calls_ok` counts the calls that answered on their first
try and leaves out the healed ones; `calls_answered` counts both, and `events_complete`
says whether the run's own event log was written from its first to its last line (a run
is `PASS` only when it was). A second run in the same folder first moves the earlier run's
files to `/tmp/rift-runs/`, and a second run anywhere on the machine refuses to start while
the first lives (both would drive the one app). After three calls that fail in a row the run
stops and says so.

On GitHub, dispatch **Wazi Quota Smoke** from the Actions tab; it uploads the same
evidence as an artifact. Recount a downloaded artifact with `--archived` (its mtimes are
download times, not the run's).

**If a run fails here.** On a long-lived machine whose IP and nearby WARP exits are already
burned (a shared sandbox after a few hundred calls), the first calls hit the wall at once
and the app can take many minutes to find an exit it does not already hold as burned; its
own ledger decides, and the scripts only read it. The heal waits for that rotation, then
bounces anyway and probes; when the probe answers with the
wall the heal moves on to the next rotation, up to three exits. If the app has nothing
fresh, the run stops after three failures in a row (`WAZI_SMOKE_MAX_FAILS`) and the heal's
last line says how many exits the app holds as burned. The heal waits `WAZI_ROTATION_WAIT_S`
(600 s) for a rotation; on a machine where the app takes longer, raise it, or run on a
fresh IP. This is finding F4 of [docs/baseline.md](docs/baseline.md): the wait is a fixed
number, now long enough for the runs measured so far.

**The scripted checks.** `bash verify/test_patterns.sh`, `bash verify/test_doctor.sh`,
`bash verify/test_smoke_harness.sh` and `python3 -I scripts/test_events_evidence.py` need
only this repository. `bash verify/test_heal.sh` compares our lifecycle script with the
unmodified upstream template and needs that template beside the repository: clone
`ranigain2-web/wazi-code-actions-template` into a `sources/` folder next to the repository
and check out `c909c57e`, or point `UPSTREAM_START_SCRIPT` at its `start_wazi_app.sh`. CI
does this for you; `python3 -I verify/heal_model.py` is the model of the heal and needs
nothing else.

## How the heal works

```
opencode run ──attach──► background service ──► loopback egress gateway ──► verified WARP exit
                                   ▲                        ▲
                        service.json              egress.json (ground truth)
```

The engine's traffic always goes to one loopback address. A rotation is an upstream swap
behind that address; the script then bounces the app so long-lived connections re-bind
through the new exit. The app's own 2-second watchdog and ledger decide which exits are
burned (`egress.json`); the scripts only read that state and never guess.

A `heal` is a bounded loop, and only a probe decides its outcome:

1. wait for a new rotation (or, after the wait, bounce anyway);
2. bounce the app, wait for the gateway to carry traffic;
3. probe up to `WAZI_HEAL_PROBE_TRIES` (3) times: the engine can refuse the first probes
   while it comes up after the bounce;
4. if the probe answers with the wall, the exit was already used up before this run landed
   on it: record it (`heal.exhausted`) and go back to step 1 for the next rotation, up to
   `WAZI_HEAL_MAX_EXITS` (3) exits;
5. `heal verified` only when a probe answered; anything else is `heal.failed`.

Each step writes one JSON line to `events.jsonl`; [docs/events.md](docs/events.md) lists
them. `scripts/events_evidence.py` reads a log back and refuses a heal whose recorded
probes, exits or seconds disagree with its own events.

## Honest limits

- The runtime needs Linux with Xvfb. There is no native desktop GUI in RIFT.
- Free-tier windows are keyed to the egress IP and shared with strangers on the same exit,
  so heal counts vary a lot between a fresh GitHub runner and a busy sandbox; the baseline
  records both.
- The evidence verifier checks that each call answered with its own marker and that the
  script's summary adds up. It cannot tell whether the model's answer was clever, only that
  it arrived, and it does not audit the summary's elapsed time. The events validator checks
  a heal against its own events; it cannot tell whether the probe's answer was true.
- The exit an app reports is logged, never used to decide anything: it changes within one
  rotation (MASQUE and WireGuard, IPv4 and IPv6), as the GitHub runs show.
- The checks run on scripted fakes (a fake engine, a fake app). The real app's behaviour is
  proven only by the hammers, which each ran 150 calls on GitHub and in the sandbox; a
  condition none of them met (for example three walled exits in a row on the real app) is
  proven only on the fakes.
- Every prompt, including the smoke's, leaves this machine through a Cloudflare WARP exit
  to a third-party free-tier provider. Nothing in RIFT changes where the model traffic goes.
- The install puts about 780 MB under `~/wazi`, plus state under
  `~/.config/ai.wazicode.desktop`, `~/.local/share/opencode` and `~/.local/state/opencode`,
  and a binary at `~/.local/bin/opencode`. To remove it, stop the app
  (`bash .github/scripts/start_wazi_app.sh` has no stop mode; `pkill -f ai.wazicode` and
  `pkill -f "opencode-cli serve"`), then delete those paths.
- The secret guard is a local git hook, not a server-side check; it only runs in clones
  that enable it.

## License

MIT for the files RIFT authored. The runtime is copied from
`ranigain2-web/wazi-code-actions-template`, which ships no license; its use here is
authorized by the RIFT project owner, who is not the upstream author, and the MIT grant
does not extend to those files. See the attribution and the caveat in [`LICENSE`](LICENSE).
