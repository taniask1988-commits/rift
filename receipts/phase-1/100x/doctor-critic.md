# Doctor bar: blind critic, round 1 (2027-01-01)

Bar (BRIEF.md section 7, gauntlet): `flutter doctor -v`, the documented example at
<https://docs.flutter.dev/resources/bug-reports>. The bar for the doctor was not named by
the brief; this reference was chosen because it is the environment check most developers
know, it is fetchable, and its output is comparable line for line.

## Setup

- Output A: `bash .github/scripts/rift_doctor.sh` on the sandbox at 06:10 UTC, while the
  app's current exit was at the free-tier wall (a real failing state); exit 1; 2.6 s.
- Output B: the `flutter doctor -v` example from the page above; exit 0.
- Critic: a separate agent with a fresh context (general-purpose, the only model
  available in this session), given the two outputs and the reference URL, told to pick
  one winner and name the single biggest remaining gap in each. It was not told which
  output is RIFT's.
- **Not fully blind:** the critic could tell which output was ours from the text itself
  (A's summary line says "rift doctor" and its fix names `.github/scripts/start_wazi_app.sh`).
  It said so in its answer. A stricter round would strip those strings.

## Verdict (the critic's words, condensed; the full answer is in the session log)

Winner: A (RIFT's doctor).

Why: A marks the failing check, names the cause ("free-tier window exhausted on the
current exit"), prints a fix command under it, ends with a count ("rift doctor: 1
check(s) failed.") and exits 1. B, as shown, is a status listing: everything passes, it
ends on a device line with no verdict, and the reader has to count six checkmarks. B's
documented purpose is to be pasted into a bug report, not to say what to do next.

Biggest remaining gap in the winner (A): the fix is fragile and unexplained. It is
relative to the current directory, nothing says what `heal` does or when the window
resets, `autoRotate=True` passes on the egress line although the exit was not rotated
off the exhausted window, and pass lines carry unexplained internals (`burned_buckets=7`,
`photon_rs_bg.wasm`).

Biggest remaining gap in the loser (B): no verdict and no judgment; values are listed
without saying whether they are good enough; the Java version is printed twice.

## What changed after round 1 (commit `b637993`)

- The fix lines name the script by its absolute path and say what it does.
- `burned_buckets` is now `burned_exits`, the same name the heal's failure line uses.
- The shims line no longer names an internal file.

Not changed: the egress line still reports `autoRotate` as the app reports it. The probe
line now says the egress line tells how many exits the app holds as burned, which is the
explanation for a window that is not rotated away.
