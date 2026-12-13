"""The first persisted classification determines the review denominator."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/triage_gate_eval.py"


class Coverage(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.history = self.home / "private-history.jsonl"
        self.labels = self.home / "private-labels.jsonl"

    def evaluate(self, *args, success=True):
        paths = [p for p in (self.history, self.labels) if p.is_file()]
        before = {p: p.read_bytes() for p in paths}
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--proposals", str(self.history), *map(str, args)],
            capture_output=True, text=True, env={"HOME": str(self.home), "PATH": os.environ["PATH"]},
        )
        self.assertEqual(before, {p: p.read_bytes() for p in paths})
        for private in ("private-", str(self.home), "Traceback"):
            self.assertNotIn(private, result.stdout + result.stderr)
        if not success:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertTrue(result.stderr)
            return None
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        data = json.loads(result.stdout)
        self.assertEqual(set(data), {"proposals"})
        return data["proposals"]

    def test_first_stage_counts_unlabeled_and_repeated_rows_once(self):
        events = [
            ("a", "pending"), ("a", "executing"), ("a", "done"),
            ("b", "review"), ("b", "dismissed"), ("c", "pending"),
            ("c", "pending"), ("c", "review"), ("c", "review"), ("c", "done"),
            ("d", "listed"), ("e", "hidden"), ("f", "done"), ("f", "review"),
        ]
        self.history.write_text("\n".join(json.dumps({
            "id": "private-" + key, "stage": stage, "text": "private-text", "routeName": "private-route",
        }) for key, stage in events))
        plain = self.evaluate()
        self.assertIsNone(plain["labels"])
        self.assertIsNone(plain["accuracy"])
        self.assertEqual(plain["utterances"], 6)
        self.assertEqual(plain["initial"], {"pending": 2, "review": 1, "listed": 1, "hidden": 1, "unknown": 1})
        self.assertEqual(plain["candidates"], 3)
        self.assertEqual(plain["initial_review_rate"], 1 / 3)
        self.assertEqual(plain["pending_to_review"], 1)
        self.assertEqual(plain["send_starts"], {"timer": 0, "manual": 0, "unknown": 1})
        self.labels.write_bytes(b'\n'.join([
            b'{"id":"private-b","outcome":"drop"}', b'{"id":"private-b","outcome":"memo"}',
            b'{"id":"private-c","target":["action:self_task"]}', b'{"id":"private-missing","expect":"memo"}',
            b'{"id":"private-d","target":["thought"]}',
            b'{"id":"private-a","outcome":"private-invalid"}', b'{"id":"private-a","target":["unjudged:error"]}',
            b'private-broken',
        ]))
        joined = self.evaluate(self.labels)
        self.assertEqual(joined["labels"], {"pending": 1, "review": 1, "other": 1, "unlabeled_candidates": 1,
                                            "unmatched": 1, "unreadable_lines": 3})
        self.assertEqual({**joined, "labels": None}, plain)

    def test_only_executing_counts_each_send_attempt(self):
        events = [
            ("a", "pending", None), ("a", "pending", None),
            ("a", "executing", "timer"), ("a", "failed", "timer"),
            ("a", "executing", "manual"), ("a", "done", "manual"),
            ("b", "pending", None), ("b", "executing", "manual"),
            ("c", "executing", "private-future"), ("c", "done", None),
            ("d", "executing", []), ("e", "executing", None),
        ]
        self.history.write_text("\n".join(json.dumps({
            "id": "private-" + key, "stage": stage, "sendTrigger": trigger, "deadline": 1, "updatedAt": 1,
        }) for key, stage, trigger in events))
        got = self.evaluate()
        self.assertEqual(got["send_starts"], {"timer": 1, "manual": 2, "unknown": 3})
        self.assertEqual((got["utterances"], got["candidates"]), (5, 2))
        self.assertIsNone(got["accuracy"])

    def test_broken_or_unavailable_first_classification_does_not_become_a_candidate(self):
        self.history.write_bytes(b'\n'.join([
            b'{"id":"private-x","stage":"private-new-stage"}', b'{"id":"private-x","stage":"pending"}',
            b'{"id":"private-y"}', b'{"id":"private-z","stage":[]}', b'{"stage":"pending"}',
            b'{"id":true,"stage":"review"}', b'{"id":" ","stage":"pending"}', b'\xff', b'{"private-text":',
        ]))
        self.labels.write_text("")
        got = self.evaluate(self.labels)
        self.assertEqual((got["utterances"], got["initial"]["unknown"], got["unreadable_lines"]), (3, 3, 5))
        self.assertEqual(got["candidates"], 0)
        self.assertIsNone(got["initial_review_rate"])
        self.assertIsNone(got["accuracy"])
        self.assertEqual(got["labels"]["unlabeled_candidates"], 0)

    def test_no_file_is_not_an_empty_history(self):
        self.evaluate(success=False)
        self.history.write_text("")
        empty = self.evaluate()
        self.assertIsNone(empty["initial_review_rate"])
        self.assertEqual(empty["send_starts"], {"timer": 0, "manual": 0, "unknown": 0})
        self.evaluate(self.labels, success=False)
        self.evaluate("--sweep", success=False)
        self.evaluate("--recorded", success=False)
        self.evaluate("--root", self.home, success=False)
        self.evaluate("private-first", "private-extra", success=False)
        self.evaluate("--sweep=private-option", success=False)


if __name__ == "__main__":
    unittest.main()
