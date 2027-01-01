# Events — `events.jsonl`

Every run of the RIFT lifecycle writes one JSON object per line to
`events.jsonl`, beside the smoke's call files. The smoke always writes to
`events.jsonl` in its run folder (`/tmp/wazi-smoke/` unless `RIFT_RUN_DIR` is
set); `start_wazi_app.sh` and `rift_doctor.sh` write to `RIFT_EVENTS_FILE`
(default `/tmp/wazi-smoke/events.jsonl`), which the smoke sets to its own run
folder, so a run's events are in one place. The file is uploaded by the
upstream workflow unchanged because it sits in the folder the workflow already
uploads.

`ts` is the time the line was written, in milliseconds. Lines are ordered by
their position in the file, not by `ts`: two lines written by different
processes can be a few hundred milliseconds apart in the other order (a
`service.alive` line stamped just after the `egress.routing` line that follows
it, in GitHub run `53102642410`). Read a heal from `heal.begin` to the next
`heal.verified` or `heal.failed` by position. A smoke run is `PASS` only when
its log holds the run's first line (`run.begin`) and its last
(`run.summary`); the summary's `events_complete` line says so.

The writer is `.github/scripts/rift_events.sh` (`rift_emit`). It prints
nothing, so the scripts' text output is unchanged. Values that look like
numbers are written unquoted; everything else is a string with quotes,
backslashes, tabs and newlines escaped. No event carries a gateway URL, a
password or a token: the active exit is reported as `transport` and `exit_ip`
only.

## Fields every event has

| Field | Type | Meaning |
|---|---|---|
| `ts` | integer | Unix time in milliseconds, read when the event is written |
| `event` | string | One of the names below |

## Events

| `event` | Written by | Fields |
|---|---|---|
| `start.begin` | `start_wazi_app.sh start` | `passes` |
| `app.launch` | every launch | `display` |
| `service.alive` | when the engine's HTTP port answers | `url`, `waited_s` |
| `egress.routing` | when `egress.json` reports routing on | `waited_s`, `transport`, `exit_ip` |
| `gateway.ready` | when the loopback gateway carries traffic | `port`, `waited_s` |
| `gateway.timeout` | when it does not within `WAZI_GATEWAY_WAIT_S` | `port`, `waited_s`, `last_code` |
| `probe` | every probe, in start and in heal | `phase` (`start` or `heal`), `verdict` (`ok`, `wall`, `other`), `rc`, `seconds`, and on a failure `out_bytes` |
| `start.ready` | start passed its probe | `pass`, `seconds`, `rotations`, `transport`, `exit_ip` |
| `start.failed` | start used all its passes, or stopped before any probe | `passes`, `seconds`, `transport`, `exit_ip`, and `reason` (`launch`, `service`, `bounce`) when it stopped before the passes ran out |
| `rotation.observed` | the ledger records a rotation newer than when the wait began (decided on the newest time in the cumulative `history[]`; `from` and `to` are the rolling `rotations[]` lengths before and after, for reading only, and `to` can be smaller than `from` on a long-lived machine) | `from`, `to`, `waited_s`, `transport`, `exit_ip` |
| `rotation.timeout` | it did not within `WAZI_ROTATION_WAIT_S` | `waited_s`, `transport`, `exit_ip` |
| `bounce.begin` | before the app is stopped | — |
| `bounce.done` | after service and egress are back | `seconds` |
| `heal.begin` | `heal` mode starts | `rotations`, `transport`, `exit_ip` |
| `heal.verified` | a probe answered after a bounce | `probes`, `exits`, `seconds`, `rotations`, `transport`, `exit_ip` |
| `heal.exhausted` | the exit a rotation landed on already answers with the wall; the heal moves to the next rotation | `exits` (1-based count of exits tried), `max_exits`, `probes`, `rotations`, `transport`, `exit_ip` |
| `heal.failed` | the probe budget ran out per exit, every exit was at the wall, there was no rotation to move to, or the bounce itself failed | `probes`, `exits`, `verdict`, `seconds`, `rotations`, `transport`, `exit_ip`, `burned_exits` (how many exits the app's ledger holds as burned; many means no fresh exit could come), and `reason` (`bounce`) when the app did not come back and `verdict` is 0 |
| `run.begin` | the smoke starts | `calls`, `model`, `rotations`, `transport`, `exit_ip` |
| `call` | every smoke call | `seq`, `attempt`, `verdict` (`ok`, `wall`, `other`), `rc`, `seconds`, `rotations` |
| `call.retry` | a non-quota failure is retried once | `seq`, `reason`, `settle_s` |
| `call.failed` | a call is given up | `seq`, `verdict`, `consecutive_fails` |
| `wall.hit` | a call met the free-tier wall | `seq`, `rotations`, `transport`, `exit_ip` |
| `run.stopped` | the stop rule fired | `reason`, `at_call` (the call whose failure stopped the run) |
| `run.summary` | the smoke's summary was written | `ok`, `healed`, `failed`, `attempted`, `calls`, `rotations_start`, `rotations_end`, `elapsed_s`, `stopped` |
| `doctor.begin` | `rift_doctor.sh` starts | `repair`, `probe` |
| `doctor.check` | each doctor check | `check`, `status` (`ok`, `fail`, `skip`), `detail`, `repair` |
| `doctor.repair` | the doctor re-staged the CLI | `what`, `from` |
| `doctor.rechecked` | checks re-run after a repair | `checks` |
| `doctor.summary` | the doctor is done | `failed`, `checks` |

## Reading a heal back

A heal starts at `heal.begin` and ends at `heal.verified` or `heal.failed`;
`seconds` on the ending event is the heal's wall time. Between them, the
`probe` events with `phase=heal` show each try: a first probe with
`verdict=other` and `out_bytes=0` followed by one with `verdict=ok` is the
phase-0 finding F1, healed by the retry.

A heal can try more than one exit. `heal.exhausted` says the exit a rotation
landed on already answered with the wall (`verdict=wall`); the heal then waits
for the next rotation, bounces again and probes again. `exits` on
`heal.verified` and `heal.failed` is the number of exits tried, which is also
the number of `bounce.begin` events in the heal. This is finding F7 (GitHub
run 53088972289, call 40): WARP egress IPs are shared, so a fresh exit can be
used up already, and the next rotation is fine. The exit IP the app reports
is logged but never used to decide anything, because it changes within one
rotation (MASQUE and WireGuard, IPv4 and IPv6).

## Validation

`scripts/events_evidence.py <events.jsonl>` checks that every line is a JSON
object with an integer `ts` and a known `event`, that the fields of each event
match this table, that no event carries a credential-like value, and that each
heal's ending event agrees with the probes between its bounds. It exits 0 when
the file is complete and 1 otherwise, and prints the heal durations it found.
