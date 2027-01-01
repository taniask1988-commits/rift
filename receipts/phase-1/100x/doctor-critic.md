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

---

# Doctor bar: blind critic, round 2 (2027-01-01, after review round 1, finding F14)

## Setup

- Output A: `bash .github/scripts/rift_doctor.sh` on a healthy sandbox (probe answered in
  3.4 s, exit 0), with every project and product name replaced by a generic word
  (`grep -ci "rift\|wazi\|opencode\|warp\|xvfb"` on the text given to the critic: 0).
- Output B: the same `flutter doctor -v` example as round 1. It names its own tool in every
  category line; that cannot be stripped without altering the fetchable reference, so the
  comparison stays asymmetric in that one respect and the critic was told so.
- Critic: a different fresh-context agent (general-purpose, the only model available in
  this session), told not to look either tool up, to pick one winner and name the biggest
  gap in each. It was not told which output is RIFT's.

## Verdict (the critic's words, condensed)

Winner: A (RIFT's doctor).

Why: A gives one line per check; six of its ten lines report a live result with its value
("sha256 … matches the patched CLI", "answered FC_OK in 3.4s"); the ten-second read is
eleven lines; it closes with an explicit verdict matched by exit code 0, so a complete run
is distinguishable from a truncated one; a failure promises to be the same "name: observed"
line under a different marker. B takes 25 lines for six categories and says what is
installed and where, not whether it works; as shown it ends on a device line with no verdict.

Biggest remaining gap in the winner (A): the one-line grammar leaves no slot for "what to
do next", and the egress line is a key=value dump of about 120 columns. (In fact a failing
check prints a `fix:` line under it, which the critic could not see in a healthy output;
the egress line's length stands.)

Biggest remaining gap in the loser (B): no check exercises the toolchain; versions are
read from disk, so an installed but broken Xcode passes like a working one.

Provenance: the critic recognised B as the widely used tool from its own text ("near
certain") and took A by elimination; so this round was blind as to A and could not be blind
as to B.

## Result

Two rounds, two picks of our output. The gap named in round 1 (the fix line) was fixed
before round 2; the gap named in round 2 (the egress line's length) is open.
