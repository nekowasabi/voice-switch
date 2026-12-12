"""journal_triage.gate: the same lines as TriageClassifier.sessionTalk / worthKeeping (tests/triage/main.swift "gates")."""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))
import journal_triage as jt  # noqa: E402
import triage_gate_eval


class Gate(unittest.TestCase):
    def test_lines_match_the_app(self):
        g = jt.gate
        self.assertEqual(g("修正してください", ["thought"], {"needs_local": 0.7, "keep_note": 0.79}), "session")
        self.assertEqual(g("いったん使ってみて、メモ", ["thought"], {"needs_local": 0.79, "keep_note": 0.81}), "memo")
        self.assertEqual(g("冬休みは年末に", ["thought"], {"needs_local": 0.69, "keep_note": 0.7}), "memo")
        self.assertIsNone(g("いいですね", ["thought"], {"needs_local": 0.1, "keep_note": 0.69}))
        self.assertEqual(g("アレクサ、今何時?", ["action:look_up"], {"needs_local": 0.0, "keep_note": 0.0}), "session")
        self.assertIsNone(g("うん", ["filler"], {"needs_local": 0.9, "keep_note": 0.9}))
        self.assertIsNone(g("古いキャッシュ", ["thought"], None))
        self.assertIsNone(g("古いキャッシュ", ["thought"], {"wants_action": 0.1}))  # answers cached before the gates
        self.assertIsNone(g("会議の話", ["thought"], {"needs_local": 0.1, "keep_note": 0.79}, "自動"))
        self.assertEqual(g("会議の話", ["thought"], {"needs_local": 0.1, "keep_note": 0.8}, "自動"), "memo")
        self.assertEqual(g("口述", ["thought"], {"needs_local": 0.1, "keep_note": 0.7}, "ウェイク"), "memo")


class Outcome(unittest.TestCase):
    def test_where_rows_go(self):
        def o(text, destinations, answers):
            entry = jt.Utterance(datetime.min, text, None, None, None)
            return jt.outcome((entry, "mac", destinations, answers))

        def a(local=0.0, keep=0.0):
            return {"needs_local": local, "keep_note": keep}
        self.assertEqual(o("うん", ["filler"], a(keep=0.9)), "drop")
        self.assertEqual(o("修正して", ["action:look_up"], a(local=0.9)), "drop")
        self.assertEqual(o("使ってみて、メモ", ["action:look_up"], a(local=0.9, keep=0.85)), "memo")
        self.assertEqual(o("天気を調べて", ["action:look_up"], a(local=0.1)), "route:look_up")
        self.assertEqual(o("天気を調べて", ["action:look_up"], a(local=0.3)), "review")
        self.assertEqual(o("牛乳", ["action:self_task"], a()), "memo")
        self.assertEqual(o("あれを", ["unjudged:kind"], a(keep=0.9)), "memo")
        self.assertEqual(o("あれを", ["unjudged:kind"], a()), "review")
        self.assertEqual(o("あれを", ["action:look_up", "action:delegate"], a()), "review")
        self.assertEqual(o("冬休み", ["thought"], a(keep=0.7)), "memo")
        self.assertEqual(o("いいね", ["thought"], a(keep=0.6)), "drop")
        self.assertEqual(o("不明", ["unjudged:error"], None), "missing")

    def test_light_route_uses_saved_bands(self):
        entry = jt.Utterance(datetime.min, "画面を明るくして", "自動", None, None)
        answers = {"kind_computer_change": 0.72, "kind_delegate": 0.54}
        row = (entry, "mac", ["action:computer_change"], answers)
        self.assertEqual(jt.outcome(row), "review")
        self.assertEqual(jt.outcome(row, thresholds={"kind_delegate": {"no": 0.54, "yes": 0.7}}),
                         "route:computer_change")
        self.assertEqual(jt.outcome((entry, "mac", ["unjudged:kind"], {"keep_note": 0.7})), "memo")


class GateEval(unittest.TestCase):
    def test_explicit_text_stays_offline_even_with_a_key(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "labels.jsonl"
            path.write_text(json.dumps({"id": "loose", "text": "private utterance", "expect": "drop"}))
            with (mock.patch.dict(os.environ, {"HOME": folder, "TYPESAFE_API_KEY": "stub"}),
                  mock.patch.object(triage_gate_eval.jt, "ask_jev", side_effect=AssertionError("must stay offline")),
                  mock.patch.object(sys, "argv", ["triage_gate_eval.py", str(path)]),
                  contextlib.redirect_stdout(io.StringIO()) as output):
                triage_gate_eval.main()
            self.assertEqual(json.loads(output.getvalue())["missing"], 1)
            self.assertNotIn("private utterance", output.getvalue())

    def test_exact_kind_uses_last_target_and_keeps_recorded_answers_separate(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            journal = home / "root/mac"
            cache = home / "Library/Caches/voice-switch/triage/mac"
            for directory in (journal, cache):
                directory.mkdir(parents=True)
            day = "2026-03-04"
            questions = jt.question_hash(jt.load_questions())
            base = {q: 0.05 for q in (*jt.QUESTION_IDS, *jt.GATE_IDS)} | {"wants_action": 0.95}
            task = base | {"kind_self_task": 0.95}
            draft = base | {"kind_write_text": 0.95}
            rows = [
                ("a", task, "self_task"), ("b", task, "write_text"),
                ("c", task | {"kind_write_text": 0.93}, "write_text"),
                ("d", None, "write_text"), ("e", draft, None),
            ]
            labels = [{"id": key, "device": "mac", "day": day, "outcome": "memo",
                       "target": [f"action:{kind}"] if kind else [], "answers": draft,
                       "question_hash": "old" if key != "e" else "older"} for key, _, kind in rows]
            path = home / "labels.jsonl"
            path.write_text("\n".join(map(json.dumps, [labels[1] | {"target": ["action:self_task"]}, *labels])))
            (journal / f"{day}.jsonl").write_text("\n".join(json.dumps({
                "id": key, "text": "private utterance", "timestamp": f"{day}T10:00:00+09:00",
            }) for key, _, _ in rows))
            (cache / f"{day}.jsonl").write_text("\n".join(json.dumps({
                "id": key, "question_hash": questions, "context": True,
                "journal_hash": "test", "answers": answers,
            }) for key, answers, _ in rows))
            def evaluate(*flags):
                result = subprocess.run(
                    [sys.executable, "-m", "scripts.triage_gate_eval", str(path), "--root", str(journal.parent), *flags],
                    cwd=Path(__file__).parents[1], env={"HOME": str(home), "PATH": os.environ["PATH"]},
                    check=True, capture_output=True, text=True,
                )
                self.assertNotIn("private utterance", result.stdout + result.stderr)
                return json.loads(result.stdout)
            current = evaluate()
            self.assertEqual((current["labels"], current["right"], current["missing"]), (5, 3, 1))
            self.assertNotIn("recorded", current)
            routing = current["routing"]
            self.assertEqual((routing["right"], routing["review"], routing["review_rate"]), (1, 1, 0.25))
            self.assertEqual((routing["automatic"], routing["automatic_right"], routing["automatic_unknown"]), (3, 1, 1))
            self.assertEqual(routing["automatic_precision"], 0.5)
            self.assertEqual(evaluate("--sweep")["sweep"]["best"][0]["routing"], routing)
            separate = evaluate("--recorded")
            self.assertEqual(separate.pop("recorded"), {
                "old": {"labels": 4, "missing": 0, "right": 3, "review": 0, "review_rate": 0,
                        "automatic": 4, "automatic_right": 3, "automatic_unknown": 0, "automatic_precision": 0.75},
                "older": {"labels": 1, "missing": 0, "right": 0, "review": 0, "review_rate": 0,
                          "automatic": 1, "automatic_right": 0, "automatic_unknown": 1, "automatic_precision": None},
            })
            self.assertEqual(separate, current)

    def test_missing_journal_file_and_text_without_answer_stay_in_total(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            labels = home / "labels.jsonl"
            labels.write_text("\n".join(map(json.dumps, [
                {"id": "gone", "device": "journal", "day": "2026-01-01", "outcome": "drop"},
                {"id": "loose", "text": "調べて", "expect": "drop"},
            ])))
            result = subprocess.run(
                [sys.executable, "-m", "scripts.triage_gate_eval", str(labels), "--root", str(home / "gone.jsonl")],
                cwd=Path(__file__).parents[1], env={"HOME": str(home), "PATH": os.environ["PATH"]},
                check=True, capture_output=True, text=True,
            )
            got = json.loads(result.stdout)
            self.assertEqual((got["labels"], got["missing"], got["right"]), (2, 2, 0))
            self.assertIsNone(got["routing"]["review_rate"])
            self.assertIsNone(got["routing"]["automatic_precision"])

    def test_current_answers_only_and_same_denominator_in_sweep(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            journal = home / "root" / "mac"
            cache = home / "Library/Caches/voice-switch/triage/mac"
            for directory in (journal, cache):
                directory.mkdir(parents=True)
            day = "2026-01-01"
            digest = jt.question_hash(jt.load_questions())
            answers = {q: 0.05 for q in (*jt.QUESTION_IDS, *jt.GATE_IDS)}
            cases = {
                "filler": ("drop", {"is_filler": 0.95}),
                "old": ("drop", {}),
                "no-context": ("drop", {}),
                "absent": ("drop", {}),
                "uncached": ("drop", {}),
                "close": ("memo", {"kind_self_task": 0.72, "kind_write_text": 0.69}),
                "tie": ("memo", {"kind_self_task": 0.85, "kind_write_text": 0.85}),
                "dominant": ("memo", {"kind_self_task": 0.95, "kind_write_text": 0.72}),
                "single-best": ("route:computer_change", {"kind_computer_change": 0.62}),
                "session": ("drop", {"kind_delegate": 0.95, "needs_local": 0.9}),
            }
            labels = home / "labels.jsonl"
            rows = [{"id": key, "device": "mac", "day": day, "outcome": expected}
                    for key, (expected, _) in cases.items()]
            labels.write_text("\n".join(map(json.dumps, [rows[0] | {"outcome": "memo"}, *rows])))
            (journal / f"{day}.jsonl").write_text("\n".join(json.dumps({
                "id": key, "text": "private utterance", "timestamp": f"{day}T10:00:00+09:00",
            }) for key in cases if key != "absent"))
            stored = cache / f"{day}.jsonl"
            content = "\n".join(json.dumps({
                "id": key, "question_hash": "stale" if key == "old" else digest,
                "context": key != "no-context", "journal_hash": "test",
                "answers": answers | {"wants_action": 0.05 if key == "filler" else 0.95} | override,
            }) for key, (_, override) in cases.items() if key != "uncached")
            stored.write_text(content)
            script = Path(__file__).parents[1] / "scripts/triage_gate_eval.py"
            result = subprocess.run([sys.executable, str(script), str(labels), "--root", str(journal.parent), "--sweep"],
                                    env={"HOME": str(home), "PATH": os.environ["PATH"]},
                                    check=True, capture_output=True, text=True)
            got = json.loads(result.stdout)
            self.assertEqual(got["labels"], 10)
            self.assertEqual(got["right"], 4)
            self.assertEqual(got["wrong"], {"drop -> missing": 4, "memo -> review": 2})
            self.assertEqual(got["missing"], 4)
            self.assertEqual(got["sweep"]["best"][0]["right"], 4)
            self.assertEqual(stored.read_text(), content)
            self.assertNotIn("private utterance", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
