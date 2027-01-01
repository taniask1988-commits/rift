# Round 2 findings: is RIFT phase 1 ready to ship

Judge: round 2 of 2, lens "ready to ship". Head judged: 6b7205d on branch phase-1.
(The judge's Write tool refused this file; the builder saved the judge's text as it was returned, unchanged.)

## What was run

- bash .github/scripts/rift_doctor.sh on the live sandbox: 10 ticks, exit 0, 4.2 s, probe answered FC_OK in 2.9 s.
- The documented run command: start_wazi_app.sh, then a 150-call smoke (RIFT_RUN_DIR=/tmp/judge-smoke-150). Start passed on pass 3 after 446 s. The smoke answered calls 1-39, hit the wall at call 40, and was in its heal when I stopped it at my time limit.
- A 3-call live smoke (PASS, 9 s), validated with events_evidence.py and smoke_evidence.py.
- verify/test_heal.sh (71 expectations hold, template at c909c57), verify/test_doctor.sh (23), verify/test_smoke_harness.sh (42), verify/test_patterns.sh (42), scripts/test_events_evidence.py (29 tests OK), verify/heal_model.py (413,336 runs, PASS).
- My own fake-machine runs: a heal whose bounce fails; a smoke whose event log cannot be written; a byte comparison of start, bounce and status against the template.
- My own doctor runs in a throwaway home (corrupted staged copy, with and without --repair) and --only with eight spellings.
- Recomputation of every heal duration from the kept GitHub events; validation of the three sandbox receipts.
- Skipped: screenshots and viewport checks (no screen), sound (no audio), sign-up, payments and support (none).

## Assumptions

- I ran the 150-call smoke in /tmp/judge-smoke-150 instead of /tmp/wazi-smoke to leave the builder's live folder untouched.
- I did not start two live smokes at once; the lock is checked from the code and the harness check.
- I did not independently diff stdout against the template for heal or start with a wall; the builder's verify/test_heal.sh covers those and passed when I ran it.

## F1 [blocker] Ask 7 is ticked, but no 150-call run exists for the shipped code
Where: the asks ledger row 7; receipts/phase-1/sandbox/hammer/summary.txt; receipts/phase-1/github/hammer/run-53102642410/summary.txt; .github/scripts/wazi_quota_smoke.sh
Evidence: The sandbox PASS receipt has no calls_answered line, so it came from the smoke before the F7 change; the two final-code sandbox runs FAIL and stop by the rule at 44 and 48 calls. The GitHub 150/150 PASS ran 2b863b5; `git diff --stat 2b863b5 HEAD` shows wazi_quota_smoke.sh changed by 35 lines after it (bbcc084: the PASS rule, the summary lines, the lock) and rift_patterns.sh by 5. So the shipped smoke script has never run 150 calls anywhere. start_wazi_app.sh (the heal) is unchanged since that run. Live today, the documented start needed 446 s and three passes. The README status block says the phase is not complete; the ledger says ask 7 is done.
Fix: Run the 150-call smoke on HEAD on a GitHub runner, keep the receipt under receipts/phase-1/github/, and untick ask 7 until a sandbox run on HEAD passes. Say in the ledger that ask 7's evidence is the GitHub run on HEAD.

## F2 [major] rift doctor --only runs nothing and reports success for two of its ten names
Where: .github/scripts/rift_doctor.sh lines 53 (ALL_CHECKS), 76-77 (validation), 83 (WANTED), 104 and 140 (check_xvfb, check_staged)
Evidence: `rift_doctor.sh --only Xvfb` printed only "rift doctor: all checks passed." and exited 0, with no check line. `--only "staged copy"` (the name the doctor itself prints) did the same. `--only Xvfb,probe` ran the probe and silently dropped Xvfb. `--only xvfb`, the spelling the code dispatches on, is refused with "no check named 'xvfb'", exit 2. No spelling selects the Xvfb check. This is round-1 F8's "mistyped --only is a green doctor", back for names the doctor accepts.
Fix: Validate and dispatch on the same normalised name (lower-case, spaces to hyphens, on both sides), and exit 2 when --only selects zero checks.

## F3 [major] A heal that fails inside its bounce never writes heal.failed
Where: .github/scripts/start_wazi_app.sh lines 408-415 and 432-444 (do_heal: `bounce || return 1`); docs/events.md lines 55 and 71
Evidence: On the fake machine with the service dead, `heal` exited 1 and printed "::error:: background service did not become healthy within 20s". Its events were heal.begin, rotation.timeout, bounce.begin, app.launch and then nothing. The validator reports "a heal.begin is never ended" and FAIL. docs/events.md says every heal ends at heal.failed or heal.verified, and that heal.failed carries verdict, probes and burned_exits. The same gap exists for start: a failed launch or service wait writes start.begin with no start.failed.
Fix: Emit heal.failed (with a reason such as bounce, the probes made and burned_exits) on every return path of do_heal after heal.begin, and start.failed on the failure paths of do_start. Add a scenario and a seed.

## F4 [major] Publishing would redistribute the copied runtime without a license from its author
Where: LICENSE, "Attribution and third-party notices"; docs/runtime-provenance.md line 14
Evidence: LICENSE says the upstream template ships no license, that the author "has not yet licensed them", that nothing in this repository grants rights in them, and "Redistribute them only with the author's permission". The authorization it cites is the RIFT owner's, and the owner is not the upstream author. A public release of this repository is a redistribution of those 17 files.
Fix: Get a LICENSE or written permission from the upstream author before publishing, and record it in LICENSE. Otherwise publish only RIFT's own files and fetch the template at the pinned commit in the install step.

## F5 [minor] run.begin carries the rotations field twice
Where: .github/scripts/wazi_quota_smoke.sh line 175 with rift_events.sh line 61
Evidence: My 3-call run wrote {"ts":...,"event":"run.begin","calls":3,"model":"...","rotations":3,"rotations":3,"transport":...}. The same doubled key is in 4 of the 5 kept receipts' events.jsonl; only the pre-F7 sandbox run has it once. The validator accepts it, because a JSON reader keeps the last value.
Fix: Drop "rotations=$ROTS_START" from the run.begin call; rift_emit_egress already writes it.

## F6 [minor] Documents that are not true, in new places
Where: README.md line 41; docs/baseline.md lines 267-274 and 317-318
Evidence: README says "38 of them, kept under verify/red/"; verify/red holds 39 files. The baseline's Checks table lists 36 harness, 34 pattern, 14 doctor expectations and 24 validator tests; the scripts printed 42, 42, 23 and 29 today, and the table has no row for the heal model. The last "not covered" bullet says the stripped-names critic round "is the next step"; receipts/phase-1/100x/doctor-critic.md holds that round 2.
Fix: Take the counts from the scripts' own output, add the model row, and delete the stale bullet.

## F7 [nit] The doctor appends its own lines to the last smoke run's evidence file
Where: .github/scripts/rift_events.sh line 24 (default events file)
Evidence: After my doctor runs, /tmp/wazi-smoke/events.jsonl held 39 doctor.* lines after the run's own events. The validator still passes the file.
Fix: Give the doctor its own default events file, or a --no-events switch.

## F8 [nit] The egress line is a key=value dump about 130 columns wide
Where: .github/scripts/rift_doctor.sh lines 212-219
Evidence: "[✓] egress: routing=True autoRotate=True transport=WARP built-in (WireGuard) exit_ip=2a09:bac5:3980:2646::3d0:30 burned_exits=23". The round-2 critic named this line's length as the open gap.
Fix: Print routing and burned_exits on the check line; move transport and exit_ip to an indented detail line.

## Earlier findings check

- Round 1 F1 - not fixed (disclosed in the README): the sandbox PASS receipt is from the smoke before F7; the final-code sandbox runs stop by the rule; the shipped smoke script has no 150-call run in either environment (new F1).
- Round 1 F2 - fixed, sandbox only: receipts/phase-1/cold-start/sandbox/verdict.txt reads BAR: PASS (cold start 45.8 s, engine stage warm 3.3 s, answers 3.1 s max); no GitHub runner receipt, as the README says.
- Round 1 F3 - fixed: in a throwaway home with a missing patched CLI and a corrupted staged copy, --repair printed "repair: cannot re-stage", kept three crosses and exited 1; with only the staged copy corrupted it re-staged, the hashes matched, exit 0.
- Round 1 F4 - fixed: the doctor sources rift_patterns.sh and classifies through rift_is_wall; grep finds no wall regex in rift_doctor.sh.
- Round 1 F5 - fixed: the engine event line with input 4291 classifies as other; a bare 429 is other; 429 beside "free" is wall; a content-filter text is classified before the wall; 42 cases hold.
- Round 1 F6 - fixed: with the log's path made a directory, the smoke exited 1 with events_complete: no and "VERDICT: FAIL — every call answered, but the event log ... is incomplete".
- Round 1 F7 - fixed: verify/heal_model.py visited 413,336 runs and passed every property; 29 validator tests OK.
- Round 1 F8 - not fixed: --only Xvfb and --only "staged copy" pass with zero checks; --only xvfb is refused (new F2).
- Round 1 F9 - fixed by documenting: docs/events.md says lines are ordered by position; each GitHub receipt has one line whose ts runs backwards, as documented.
- Round 1 F10 - fixed: no order-giving text on disk in scripts, workflows, docs or README; only the round-1 findings quote it.
- Round 1 F11 - fixed: my summary reads calls_answered: 3/3 beside calls_ok, and the README explains the difference.
- Round 1 F12 - fixed: the lock is one directory per user (wazi_quota_smoke.sh lines 34-45); the harness check's lock case holds (42 of 42).
- Round 1 F13 - regressed in new places: the seed count, the check counts and the critic bullet are stale again (new F6).
- Round 1 F14 - fixed: doctor-critic.md round 2 ran with every product name stripped and the critic picked our output.
- Round 1 F15 - fixed by recording it: docs/runtime-provenance.md says do_heal was restructured and will not merge cleanly with upstream.
- Round 1 F16 - fixed: the README names sources/ and UPSTREAM_START_SCRIPT; test_heal.sh ran here against sources at c909c57.

## What is good

- The heal's proof reads back from files: every heal duration in the GitHub receipts recomputes to the second from events.jsonl (159.9, 57.9, 318.1, 215.8 s), and two heals show a first probe unanswered and a second that answered.
- The template's printed text is unchanged: on my own fake-machine run, start, bounce and status printed byte-identical output to the template at c909c57; the heal code is unchanged since the GitHub 150 of 150.
- rift doctor gives ten live checks in 4 s, names the corrupted staged copy, and repairs it without touching the real install.
- The pattern table is the only place the wall's wording is written, and all four consumers use it.
- The smoke refuses PASS without a complete event log, and its stop rule and burned_exits line tell an operator why a run ended.
- The README status block and the baseline say plainly what is not proven.

## Verdict

Ready to ship: no

Would the owner keep going: Yes; the heal works and is proven on GitHub, and what is left is one 150-call run on the shipped commit and two small fixes.

Single most valuable change: Run the 150-call hammer on the shipped commit on a GitHub runner, keep the receipt, and tick ask 7 only on that evidence.

What I would cut first: `--only` in rift doctor, until its accepted names and the names it runs agree.
