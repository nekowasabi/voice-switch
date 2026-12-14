import unittest

from scripts.wake_latency_eval import grade


class WakeLatencyTests(unittest.TestCase):
    def test_first_decision_must_land_in_window(self):
        case = {"kind": "wake-lone", "wake_end_ms": 1000}
        for delta, accepted in [(-1, 0), (0, 1), (100, 1), (101, 0)]:
            with self.subTest(delta=delta):
                verdicts = [f"early-wake@{950 + delta}ms+stt50", "wake@1050ms+stt30"]
                result = grade(case, verdicts, 100)
                self.assertEqual(result["pass"], accepted)
                self.assertEqual(result["latency_ms"], delta)

    def test_missing_and_unintended_wakes_fail(self):
        self.assertEqual(grade({"kind": "wake-lone"}, [], 100)["pass"], 0)
        self.assertEqual(grade({"kind": "nonwake"}, ["wake@1040ms+stt12"], 100)["pass"], 0)
