"""Synthetic checks for score.py. No audio, UI or real destinations."""

import importlib.util
import json
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("score", Path(__file__).with_name("score.py"))
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)
evaluate = score.evaluate


def trial(i=0, **fields):
    return dict({"id": str(i), "source": "device", "context": "video",
                 "kind": "wake", "correct": True, "anchor_ms": 500,
                 "confirmed_ms": 550, "painted_ms": 600}, **fields)


def group(rows):
    return evaluate(rows)["groups"][0]


def runs():
    return [
        trial(i, variant=v, kind="task", input_id="task1", start_state="empty",
              reference="甲" * 100, raw="乙" * errors + "甲" * (100 - errors),
              expected_body="本文", body="本文", expected_sends=1, sends=1,
              elapsed_ms=ms)
        for i in range(5)
        for v, errors, ms in (("baseline", 100, 500), ("manual", 0, 10000),
                              ("candidate", 1, 100))
    ]


class ScoringTests(unittest.TestCase):
    def test_replay_draws_and_candidates_are_separate_from_device_results(self):
        row = trial(source="replay", complete=True, kind="stop", confirmed_ms=725, painted_ms=None,
                    draw_ms=726, preview_draw_ms=579, early_previews=1)
        missing = dict(row, id="1", correct=False, confirmed_ms=None, preview_draw_ms=498)
        data = group([row, missing])["candidate"]
        self.assertIsNone(data["timing"]["rate"])
        self.assertEqual(data["timing"]["within_100ms"], 0)
        self.assertEqual(data["replay_hud"]["draw_ms"]["distribution"]["median"], 226)
        self.assertEqual(data["replay_hud"]["preview_draw_ms"]["within_100ms"], 1)
        self.assertEqual(data["replay_hud"]["preview_draw_ms"]["unscored"], 1)
        self.assertEqual(data["early_previews"], 2)
        auto = dict(row, kind="auto", confirmed_ms=None, correct=False, capture_ms=640, draw_ms=579)
        data = group([auto])["candidate"]
        self.assertEqual(data["replay_hud"]["capture_ms"]["distribution"]["median"], 140)
        self.assertEqual(data["replay_hud"]["draw_ms"]["distribution"]["median"], 79)
        self.assertEqual(data["failures"], 1)

    def test_quoted_stop_is_expected_body_not_a_false_trigger(self):
        row = trial(kind="none", context="quoted", exposure_ms=3200, false_wakes=0,
                    false_stops=0, expected_body="入力ストップという言葉", body="入力ストップという言葉")
        self.assertEqual(group([row])["candidate"]["correct"], 1)
        row["body"] = ""
        self.assertEqual(group([row])["candidate"]["failures"], 1)

    def test_all_attempts_and_both_deadlines(self):
        for kind in ("auto", "wake", "stop"):
            rows = [trial(0), trial(1, confirmed_ms=601, painted_ms=625),
                    trial(2, painted_ms=601), trial(3, correct=False),
                    trial(4, painted_ms=None, draw_ms=580, decision_ms=550),
                    trial(5, correct=None)]
            timing = group([dict(row, kind=kind) for row in rows])["candidate"]["timing"]
            self.assertEqual(timing["within_100ms"], 1)
            self.assertEqual(timing["rate"], 1 / 6)
            self.assertEqual(timing["misses"], 1)
            self.assertEqual(timing["late"], 2)
            self.assertEqual(timing["missing"], 2)
            self.assertEqual(timing["confirmed_ms"]["median"], 50)
            self.assertEqual(timing["painted_ms"]["max"], 125)

    def test_no_internal_or_simulated_success(self):
        self.assertEqual(evaluate([])["groups"], [])
        for fields in ({"source": "replay"}, {"painted_ms": None, "draw_ms": 590},
                       {"anchor_ms": None}, {"confirmed_ms": None}):
            timing = group([trial(**fields)])["candidate"]["timing"]
            self.assertEqual(timing["within_100ms"], 0)
            self.assertEqual(timing["missing"], 1)

    def test_exposure_and_context(self):
        rows = [trial(i, kind="none", exposure_ms=900000, false_wakes=i,
                      false_stops=1, correct=False) for i in range(2)]
        rows.append(trial(2, context="quiet", kind="none", exposure_ms=0,
                          false_wakes=0, false_stops=0))
        video, quiet = evaluate(rows)["groups"]
        self.assertEqual(video["candidate"]["false_wakes_per_hour"], 2)
        self.assertEqual(video["candidate"]["false_stops"], 2)
        self.assertIsNone(quiet["candidate"]["false_wakes_per_hour"])
        self.assertIsNone(quiet["candidate"]["success_rate"])
        rows[0]["exposure_ms"] = None
        self.assertIsNone(group(rows)["candidate"]["false_wakes_per_hour"])

    def test_no_negative_success_after_unwanted_effect(self):
        for fields in ({"false_wakes": 1}, {"false_stops": 1}, {"sends": 1},
                       {"body": "余計な文字"}):
            row = trial(kind="none", exposure_ms=1500)
            row.update(fields)
            self.assertEqual(group([row])["candidate"]["failures"], 1)

    def test_no_unobserved_zeroes(self):
        trial_result = group([trial(correct=None)])["candidate"]
        self.assertIsNone(trial_result["timing"]["miss_rate"])
        self.assertIsNone(trial_result["sends"]["actual"])
        self.assertIsNone(trial_result["success_rate"])
        self.assertIsNone(trial_result["raw"]["critical_errors"])

    def test_text_errors_include_silence_failures_and_important_words(self):
        result = group([
            trial(0, reference="会議は3日", raw="会議は4日", critical_terms=["3"],
                  expected_body="送らない", body="送ら", expected_sends=0, sends=2),
            trial(1, reference="音", raw="", expected_body="音", body="",
                  expected_sends=1, sends=0, correct=False),
            trial(2, reference="", raw="雑音", expected_body="", body="",
                  expected_sends=1, sends=1),
        ])["candidate"]
        self.assertEqual(result["raw"]["substitutions"], 1)
        self.assertEqual(result["raw"]["deletions"], 1)
        self.assertEqual(result["raw"]["insertions"], 2)
        self.assertEqual(result["raw"]["cer"], 4 / 6)
        self.assertEqual(result["raw"]["critical_errors"], 1)
        self.assertEqual(result["body"]["cer"], 3 / 5)
        self.assertEqual(result["sends"]["extra"], 2)
        self.assertEqual(result["sends"]["missing"], 1)
        self.assertEqual(result["sends"]["actual"], 3)

    def test_no_zero_or_partial_denominator(self):
        data = group([trial(reference="", raw="雑音")])["candidate"]
        self.assertEqual(data["raw"]["insertions"], 2)
        self.assertIsNone(data["raw"]["cer"])
        rows = [trial(1, reference="音", raw="音"), trial(2, reference="未", raw=None)]
        self.assertIsNone(group(rows)["candidate"]["raw"]["cer"])

    def test_paired_comparisons_are_separate(self):
        report = group(runs())
        self.assertEqual(report["raw_error_factor"], 100)
        self.assertIsNone(report["body_error_factor"])
        self.assertEqual(report["manual_speedup"], 100)
        self.assertEqual(report["manual"]["elapsed_ms"]["median"], 10000)
        self.assertEqual(report["candidate"]["failures"], 0)
        self.assertNotIn("本文", json.dumps(report, ensure_ascii=False))

    def test_no_unpaired_or_unsupported_claims(self):
        for rows in (runs()[:-3], sorted(runs(), key=lambda r: r["variant"]),
                     [dict(r, source="replay") for r in runs()]):
            self.assertIsNone(group(rows)["manual_speedup"])
            self.assertIsNone(group(rows)["raw_error_factor"])
        for change in ({"start_state": "other"}, {"input_id": None},
                       {"correct": False}, {"id": "unmatched"}, {"sends": 2},
                       {"elapsed_ms": None}, {"body": "wrong"}):
            rows = runs()
            rows[-1].update(change)
            self.assertIsNone(group(rows)["manual_speedup"], change)
        for change in ({"raw": None}, {"reference": "different"}):
            rows = runs()
            rows[-1].update(change)
            self.assertIsNone(group(rows)["raw_error_factor"], change)
        rows = runs()
        for row in rows[:3]:
            row["reference"] = "別の原文"
        self.assertIsNone(group(rows)["raw_error_factor"])
        for variant in ("baseline", "candidate"):
            rows = runs()
            for row in rows:
                if row["variant"] == variant:
                    row["raw"] = row["reference"]
            self.assertIsNone(group(rows)["raw_error_factor"])

    def test_reject_invalid_data(self):
        for fields in ({"id": ""}, {"correct": 1}, {"kind": "guess"},
                       {"anchor_ms": float("nan")}, {"confirmed_ms": 499},
                       {"painted_ms": 549}, {"sends": -1}, {"sends": False},
                       {"expected_sends": 2},
                       {"exposure_ms": float("inf")}, {"raw": 1}, {"elapsed_ms": 0}):
            with self.assertRaises(ValueError, msg=fields):
                evaluate([trial(**fields)])
        with self.assertRaises(ValueError):
            evaluate([trial(), trial()])


if __name__ == "__main__":
    unittest.main()
