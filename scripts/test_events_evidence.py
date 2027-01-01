#!/usr/bin/env python3
"""Tests for scripts/events_evidence.py — the validator that reads heals back.

Shapes:
  control        a well-formed file with a retried heal          -> PASS, heal read back
  planted case   one defect at a time in a copy                   -> FAIL naming it
  honest limit   a file that cannot be read                       -> exit 2

Run:  python3 -I scripts/test_events_evidence.py -v
"""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import events_evidence as ee  # noqa: E402

TOOL = HERE / "events_evidence.py"


def ev(ts, event, **fields):
    return {"ts": ts, "event": event, **fields}


def good_file() -> list[dict]:
    """A start, a run, and one heal whose first probe failed and second answered."""
    return [
        ev(1_000, "start.begin", passes=3),
        ev(1_100, "app.launch", display=":99"),
        ev(2_000, "service.alive", url="http://127.0.0.1:49374", waited_s=5),
        ev(2_010, "egress.routing", waited_s=0, transport="direct", exit_ip="-"),
        ev(2_100, "gateway.ready", port=13430, waited_s=0),
        ev(4_000, "probe", phase="start", verdict="ok", rc=0, seconds=3.6),
        ev(4_100, "start.ready", **{"pass": 1}, seconds=13.7, rotations=0, transport="direct", exit_ip="-"),
        ev(4_200, "run.begin", calls=25, model="m", rotations=0, transport="direct", exit_ip="-"),
        ev(5_000, "call", seq=1, attempt=1, verdict="wall", rc=1, seconds=1.2, rotations=0),
        ev(5_100, "wall.hit", seq=1, rotations=0, transport="direct", exit_ip="-"),
        ev(6_000, "heal.begin", rotations=0, transport="direct", exit_ip="-"),
        ev(11_000, "rotation.observed", **{"from": 0}, to=1, waited_s=5, transport="fake", exit_ip="203.0.113.1"),
        ev(11_100, "bounce.begin"),
        ev(19_000, "bounce.done", seconds=7.9),
        ev(33_000, "gateway.ready", port=13430, waited_s=14),
        ev(37_000, "probe", phase="heal", verdict="other", rc=1, seconds=3.8, out_bytes=0),
        ev(42_000, "probe", phase="heal", verdict="ok", rc=0, seconds=3.7),
        ev(42_100, "heal.verified", probes=2, seconds=36.1, rotations=1, transport="fake", exit_ip="203.0.113.1"),
        ev(43_000, "call", seq=1, attempt=1, verdict="ok", rc=0, seconds=2.5, rotations=1),
    ] + [ev(43_100 + 10 * n, "call", seq=2 + n, attempt=1, verdict="ok", rc=0, seconds=1.0, rotations=1) for n in range(24)] + [
        ev(50_000, "run.summary", ok=24, healed=1, failed=0, attempted=25, calls=25,
           rotations_start=0, rotations_end=1, elapsed_s=45, stopped="no"),
    ]


def two_exit_file() -> list[dict]:
    """A heal whose first exit answers with the wall; the second one answers."""
    return [
        ev(1_000, "heal.begin", rotations=0, transport="direct", exit_ip="-"),
        ev(6_000, "rotation.observed", **{"from": 0}, to=1, waited_s=5, transport="fake", exit_ip="203.0.113.1"),
        ev(6_100, "bounce.begin"), ev(14_000, "bounce.done", seconds=7.9),
        ev(15_000, "probe", phase="heal", verdict="wall", rc=1, seconds=0.3),
        ev(15_100, "heal.exhausted", exits=1, max_exits=3, probes=1, rotations=1, transport="fake", exit_ip="203.0.113.1"),
        ev(25_000, "rotation.observed", **{"from": 1}, to=2, waited_s=9, transport="fake", exit_ip="203.0.113.9"),
        ev(25_100, "bounce.begin"), ev(33_000, "bounce.done", seconds=7.9),
        ev(33_500, "probe", phase="heal", verdict="ok", rc=0, seconds=0.4),
        ev(33_600, "heal.verified", probes=2, exits=2, seconds=32.6, rotations=2, transport="fake", exit_ip="203.0.113.9"),
    ]


def write(folder: Path, events: list[dict]) -> Path:
    path = folder / "events.jsonl"
    path.write_text("".join(json.dumps(e) + "\n" for e in events))
    return path


class Control(unittest.TestCase):
    def test_good_file_passes_and_reads_the_heal(self):
        with tempfile.TemporaryDirectory() as tmp:
            problems, heals = ee.recount(write(Path(tmp), good_file()))
        self.assertEqual(problems, [])
        self.assertEqual(len(heals), 1)
        h = heals[0]
        self.assertEqual(h["end"], "heal.verified")
        self.assertEqual(h["probes"], 2)
        self.assertEqual(h["probe_verdicts"], ["other", "ok"])
        self.assertAlmostEqual(h["seconds"], 36.1)

    def test_empty_file_passes_with_no_heals(self):
        with tempfile.TemporaryDirectory() as tmp:
            problems, heals = ee.recount(write(Path(tmp), []))
        self.assertEqual((problems, heals), ([], []))

    def test_a_second_exit_passes_and_is_read_back(self):
        """Finding F7: the first exit is walled, the heal rotates again and verifies."""
        with tempfile.TemporaryDirectory() as tmp:
            problems, heals = ee.recount(write(Path(tmp), two_exit_file()))
        self.assertEqual(problems, [])
        self.assertEqual(len(heals), 1)
        self.assertEqual((heals[0]["end"], heals[0]["exits"], heals[0]["probes"]), ("heal.verified", 2, 2))
        self.assertEqual(heals[0]["probe_verdicts"], ["wall", "ok"])

    def test_every_schema_event_validates(self):
        # one well-formed instance of every event name in the schema
        sample = [
            ev(1, "start.begin", passes=3), ev(1, "app.launch", display=":99"),
            ev(1, "service.alive", url="u", waited_s=0), ev(1, "egress.routing", waited_s=0, transport="t", exit_ip="i"),
            ev(1, "gateway.ready", port=1, waited_s=0), ev(1, "gateway.timeout", port=1, waited_s=0, last_code="none"),
            ev(1, "probe", phase="start", verdict="ok", rc=0, seconds=1.0),
            ev(1, "start.ready", **{"pass": 1}, seconds=1.0, rotations=0, transport="t", exit_ip="i"),
            ev(1, "start.failed", passes=3, seconds=1.0, transport="t", exit_ip="i"),
            ev(1, "rotation.observed", **{"from": 0}, to=1, waited_s=0, transport="t", exit_ip="i"),
            ev(1, "rotation.timeout", waited_s=1, transport="t", exit_ip="i"), ev(1, "bounce.begin"),
            ev(1, "bounce.done", seconds=1.0),
            ev(1, "heal.begin", rotations=0, transport="t", exit_ip="i"),
            ev(1, "heal.exhausted", exits=1, max_exits=3, probes=1, rotations=1, transport="t", exit_ip="i"),
            ev(1, "heal.verified", probes=2, exits=2, seconds=0.0, rotations=0, transport="t", exit_ip="i"),
            ev(1, "run.begin", calls=1, model="m", rotations=0, transport="t", exit_ip="i"),
            ev(1, "call", seq=1, attempt=1, verdict="ok", rc=0, seconds=1.0, rotations=0),
            ev(1, "call.retry", seq=1, reason="other", settle_s=5),
            ev(1, "call.failed", seq=1, verdict=3, consecutive_fails=1),
            ev(1, "wall.hit", seq=1, rotations=0, transport="t", exit_ip="i"),
            ev(1, "run.stopped", reason="r", at_call=2),
            ev(1, "run.summary", ok=1, healed=0, failed=0, attempted=1, calls=1, rotations_start=0, rotations_end=0, elapsed_s=1, stopped="no"),
            ev(1, "doctor.begin", repair=0, probe=1), ev(1, "doctor.check", check="x", status="ok", detail="d", repair=0),
            ev(1, "doctor.repair", what="w", **{"from": "f"}), ev(1, "doctor.rechecked", checks="c"),
            ev(1, "doctor.summary", failed=0, checks=1),
        ]
        problems = []
        for e in sample:
            problems += ee.check_event(1, e)
        self.assertEqual(problems, [])


class PlantedCase(unittest.TestCase):
    def planted(self, mutate) -> list[str]:
        events = good_file()
        mutate(events)
        with tempfile.TemporaryDirectory() as tmp:
            problems, _ = ee.recount(write(Path(tmp), events))
        return problems

    def test_verified_without_an_answering_probe_is_refused(self):
        def m(evts):
            [e for e in evts if e["event"] == "probe" and e["phase"] == "heal"][-1]["verdict"] = "other"   # the last heal probe did not answer
        problems = self.planted(m)
        self.assertTrue(any("heal.verified without" in p for p in problems), problems)

    def test_probe_count_that_disagrees_is_refused(self):
        def m(evts):
            next(e for e in evts if e["event"] == "heal.verified")["probes"] = 1   # says one, logged two
        problems = self.planted(m)
        self.assertTrue(any("says probes=1 but 2" in p for p in problems), problems)

    def test_seconds_that_disagree_with_timestamps_are_refused(self):
        def m(evts):
            next(e for e in evts if e["event"] == "heal.verified")["seconds"] = 99.0
        problems = self.planted(m)
        self.assertTrue(any("timestamps give" in p for p in problems), problems)

    def test_unfinished_heal_is_refused(self):
        def m(evts):
            evts.remove(next(e for e in evts if e["event"] == "heal.verified"))   # the heal.verified line
        problems = self.planted(m)
        self.assertTrue(any("never ended" in p for p in problems), problems)

    def test_end_without_begin_is_refused(self):
        def m(evts):
            evts[:] = [e for e in evts if e["event"] != "heal.begin"]   # drop the heal.begin line
        problems = self.planted(m)
        self.assertTrue(any("without a heal.begin" in p for p in problems), problems)

    def test_failed_after_an_answering_probe_is_refused(self):
        def m(evts):
            end = next(e for e in evts if e["event"] == "heal.verified"); end["event"] = "heal.failed"; end["verdict"] = 3
        problems = self.planted(m)
        self.assertTrue(any("heal.failed although" in p for p in problems), problems)

    def test_wall_probe_followed_by_a_probe_without_a_rotation_is_refused(self):
        def m(evts):
            evts[:] = two_exit_file()
            rotations = [e for e in evts if e["event"] == "rotation.observed"]
            evts.remove(rotations[-1])       # the second rotation never happened
        problems = self.planted(m)
        self.assertTrue(any("without a new rotation" in p for p in problems), problems)

    def test_exits_that_disagree_with_the_bounces_are_refused(self):
        def m(evts):
            evts[:] = two_exit_file()
            evts[-1]["exits"] = 1            # says one exit, bounced twice
        problems = self.planted(m)
        self.assertTrue(any("says exits=1 but 2 bounce(s)" in p for p in problems), problems)

    def test_exhausted_event_at_or_over_the_budget_is_refused(self):
        def m(evts):
            evts[:] = two_exit_file()
            next(e for e in evts if e["event"] == "heal.exhausted")["exits"] = 3   # not below the budget
        problems = self.planted(m)
        self.assertTrue(any("not below the budget" in p for p in problems), problems)

    def test_verified_after_a_wall_probe_without_its_exhausted_event_is_refused(self):
        def m(evts):
            evts[:] = two_exit_file()
            evts.remove(next(e for e in evts if e["event"] == "heal.exhausted"))   # given up silently
        problems = self.planted(m)
        self.assertTrue(any("heal.exhausted event(s) for" in p for p in problems), problems)

    def test_a_run_without_its_begin_is_refused(self):
        def m(evts):
            evts[:] = [e for e in evts if e["event"] != "run.begin"]   # the first line never landed
        problems = self.planted(m)
        self.assertTrue(any("first event is not run.begin" in p for p in problems), problems)

    def test_a_summary_that_ignores_a_failed_call_is_refused(self):
        def m(evts):
            evts[-1]["failed"] = 0
            evts.insert(-1, ev(49_000, "call.failed", seq=3, verdict=3, consecutive_fails=1))
        problems = self.planted(m)
        self.assertTrue(any("but 1 call.failed event(s)" in p for p in problems), problems)

    def test_a_summary_that_claims_a_heal_the_calls_do_not_show_is_refused(self):
        def m(evts):
            evts[-1]["healed"] = 2; evts[-1]["ok"] = 23
            evts.insert(-1, ev(49_000, "wall.hit", seq=99, rotations=1, transport="t", exit_ip="i"))   # no call 99 ever answers
        problems = self.planted(m)
        self.assertTrue(any("but 1 walled call(s) answered afterwards" in p for p in problems), problems)

    def test_attempted_that_disagrees_with_the_calls_is_refused(self):
        def m(evts):
            evts[-1]["attempted"] = 24
            evts[-1]["ok"] = 23
        problems = self.planted(m)
        self.assertTrue(any("but 25 call(s) have a first attempt" in p for p in problems), problems)

    def test_unknown_event_is_refused(self):
        def m(evts):
            evts.append(ev(60_000, "heal.magic"))
        problems = self.planted(m)
        self.assertTrue(any("unknown event" in p for p in problems), problems)

    def test_missing_field_is_refused(self):
        def m(evts):
            del evts[0]["passes"]
        problems = self.planted(m)
        self.assertTrue(any("lacks passes" in p for p in problems), problems)

    def test_field_not_in_the_doc_is_refused(self):
        def m(evts):
            evts[0]["extra"] = 1
        problems = self.planted(m)
        self.assertTrue(any("not in docs/events.md" in p for p in problems), problems)

    def test_credential_in_a_value_is_refused(self):
        def m(evts):
            evts[2]["url"] = "http://wazi:wazi@127.0.0.1:49702"
        problems = self.planted(m)
        self.assertTrue(any("looks like a credential" in p for p in problems), problems)

    def test_summary_that_does_not_add_up_is_refused(self):
        def m(evts):
            evts[-1]["ok"] = 20
        problems = self.planted(m)
        self.assertTrue(any("adds up to 21" in p for p in problems), problems)

    def test_timestamp_that_is_not_an_integer_is_refused(self):
        def m(evts):
            evts[0]["ts"] = "1000"
        problems = self.planted(m)
        self.assertTrue(any("ts is not an integer" in p for p in problems), problems)

    def test_not_json_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "events.jsonl"
            path.write_text("{not json}\n")
            problems, _ = ee.recount(path)
        self.assertTrue(any("not JSON" in p for p in problems), problems)


class HonestLimit(unittest.TestCase):
    def test_missing_file_exits_2(self):
        with tempfile.TemporaryDirectory() as tmp:
            proc = subprocess.run([sys.executable, "-I", str(TOOL), str(Path(tmp) / "nope.jsonl")],
                                  capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 2)

    def test_cli_refuses_an_empty_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "events.jsonl"
            empty.write_text("")
            proc = subprocess.run([sys.executable, "-I", str(TOOL), str(empty)], capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 1)
        self.assertIn("no events in the file", proc.stdout)

    def test_cli_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            good = write(Path(tmp), good_file())
            self.assertEqual(subprocess.run([sys.executable, "-I", str(TOOL), str(good)], capture_output=True).returncode, 0)
            bad = good_file(); [e for e in bad if e["event"] == "probe" and e["phase"] == "heal"][-1]["verdict"] = "other"
            bad_path = write(Path(tmp) / "x", bad) if (Path(tmp) / "x").mkdir() is None else None
            self.assertEqual(subprocess.run([sys.executable, "-I", str(TOOL), str(bad_path)], capture_output=True).returncode, 1)


class RealEvents(unittest.TestCase):
    def test_live_events_file_when_present(self):
        path = Path("/tmp/wazi-smoke/events.jsonl")
        if not path.exists():
            self.skipTest("no live events file")
        problems, heals = ee.recount(path)
        print(f"\n  live: {len(heals)} heal(s), problems={problems}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
