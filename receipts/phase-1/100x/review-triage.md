# Triage of review round 2 (2027-01-01)

Head judged: 6b7205d. Fixed in 9c4d957 and 2ea4489 unless named.

F1 accept. True and precise: the GitHub 150/150 (run 53102642410) ran 2b863b5, and the smoke script changed after it. The 150-call smoke was dispatched on the shipped commit 2ea4489 as GitHub run 53124736103; its receipt goes under `receipts/phase-1/github/hammer/run-53124736103/` and its result is recorded in `docs/baseline.md`. Ask 7 is unticked in `.100x/project.md` until a sandbox run on the shipped code passes; that needs a fresh exit pool (a recycled sandbox), as the README says.
F2 accept. Fixed in 9c4d957: `--only` validates and dispatches on one normalised name (lower case, spaces or hyphens); `verify/test_doctor.sh` runs `--only Xvfb,"staged copy",ENGINE`, `--only xvfb` and an unknown name (30 expectations); seed doctor-only-unnormalised.
F3 accept. Fixed in 9c4d957: a heal whose bounce fails writes heal.failed with reason bounce and verdict 0; a start that stops before its probes writes start.failed with reason launch, service or bounce (`verify/test_heal.sh` S14, 78 expectations; `docs/events.md`); seeds heal-no-failed-on-bounce, start-no-failed-on-service.
F4 defer. This is the owner's decision, not the builder's: `LICENSE` already says the template's 17 files are unlicensed by their author and may be redistributed only with the author's permission, and the repository is private. Publishing needs the upstream author's written permission recorded in `LICENSE`, or a build that fetches the template at its pinned commit instead of carrying it. The README status block says so.
F5 accept. Fixed in 9c4d957: run.begin carries rotations once; `verify/test_smoke_harness.sh` refuses a repeated field in any event line.
F6 accept. Fixed in 9c4d957: the README names 42 planted defects, `docs/baseline.md` lists the checks with the counts the scripts print and a row for the heal model, and the stale critic bullet is replaced by the round-2 result.
F7 accept. Fixed in 9c4d957: the doctor writes its lines to `doctor.jsonl` beside the run folder unless a file is named explicitly.
F8 accept. Fixed in 9c4d957: the egress check line is `routing=on autoRotate=on burned_exits=N`, with the transport and the exit on an indented line under it.
