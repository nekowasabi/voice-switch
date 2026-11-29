"""A cache line is reused only when the app would reuse it too (TriageFiles.cached), and label reads it the same way.

Drives the real scripts/journal_triage.py through main() with HTTP replaced, as tests/test_journal_triage.py does. The
app decodes each line as TriageFiles.Cached, so one answer it cannot read as a Double (a string, null, 10**309,
1e-400) or a key with a lone surrogate drops the whole line; of the lines it can read, it reuses the last complete one
for the question hash. A line the app drops is asked again here and rewritten; label never observes it.
"""
import json
import tempfile
import unittest
import urllib.error

from test_journal_triage import DAY, T0, World, answers, label, listed, row

BIG = "1" + "0" * 309  # an integer JSON allows and a Double cannot hold


def seeded(tmp):
    world = World(tmp)
    world.write([row("IDS-1", T0, "発話 QZX")])
    listed(world, reply=answers(needs_local=0.2))
    return world


def line_text(world):
    (line,) = world.cached()
    return line


def write_lines(world, *lines):
    (world.cache / "private" / f"{DAY}.jsonl").write_text("".join(line + "\n" for line in lines), encoding="utf-8")


def with_answers(line, extra, **values):
    """Return a cache line text with answers changed; extra is raw JSON text put after the last answer."""
    fields = json.loads(line)
    fields["answers"] |= values
    text = json.dumps(fields)
    head, sep, tail = text.partition('"answers": {')
    body, _, rest = tail.partition("}")
    return head + sep + body + extra + "}" + rest


class CacheLineRead(unittest.TestCase):
    def test_line_the_app_cannot_decode_is_asked_again(self):
        for name, extra in (("an extra string answer", ', "extra": "bad"'),
                            ("an extra null answer", ', "extra": null'),
                            ("a gate too large for a Double", ', "keep_note": ' + BIG),
                            ("an extra answer too large for a Double", ', "verify_route": ' + BIG),
                            ("a gate that underflows", ', "keep_note": 1e-400'),
                            ("an answer key with a lone surrogate", ', "\\ud800": 0.5')):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                world = seeded(tmp)
                complete = json.loads(line_text(world))["answers"]
                if "keep_note" in extra:
                    del complete["keep_note"]
                    write_lines(world, with_answers(json.dumps({**json.loads(line_text(world)), "answers": complete}), extra))
                else:
                    write_lines(world, with_answers(line_text(world), extra))
                _, net = listed(world, reply=answers(needs_local=0.9))
                self.assertEqual(len(net.requests), 1, f"{name}: a line the app drops stood in for an answer")
                self.assertEqual(json.loads(line_text(world))["answers"], answers(needs_local=0.9), name)

    def test_extra_answer_the_app_reads_is_reused(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = seeded(tmp)
            write_lines(world, with_answers(line_text(world), ', "extra": 1.5'))
            _, net = listed(world, reply=answers(needs_local=0.9))
            self.assertEqual(net.requests, [], "a line the app reuses was asked again")

    def test_last_complete_line_wins_over_a_later_one_the_app_skips(self):
        for name, later in (("a gate left out", lambda line: json.dumps(
                                {**json.loads(line), "answers": {k: v for k, v in json.loads(line)["answers"].items()
                                                                 if k != "keep_note"}})),
                            ("an unreadable extra answer", lambda line: with_answers(line, ', "extra": "bad"', wants_action=0.9)),
                            ("another question hash", lambda line: line.replace('"question_hash": "', '"question_hash": "stale'))):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                world = seeded(tmp)
                complete = line_text(world)
                write_lines(world, complete, later(complete))
                result, net = listed(world, reply=answers(needs_local=0.9))
                self.assertEqual(net.requests, [], f"{name}: the earlier complete line was not reused")
                (item,) = result["thoughts"]
                self.assertEqual(item["answers"]["needs_local"], 0.2, name)

    def test_repeated_key_keeps_the_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = seeded(tmp)
            write_lines(world, with_answers(line_text(world), ', "needs_local": 0.9'))
            result, net = listed(world, reply=answers())
            self.assertEqual(net.requests, [])
            (item,) = result["thoughts"]
            self.assertEqual(item["answers"]["needs_local"], 0.2)


class ReplyRead(unittest.TestCase):
    # Not in tests/parity/fixtures/jev_contract.json: C#'s ParseJevPick throws on a lone surrogate in a key
    # (InvalidOperationException from TryGetProperty), so the shared runner cannot hold these rows yet.
    def test_lone_surrogate_in_a_key_the_app_reads_is_no_reply(self):
        complete = ",".join(f'"{q}":{{"type":"noul","noul":{v}}}' for q, v in answers().items())
        for name, body in (("an answer id", '{"answers":{' + complete + ',"\\ud800":{"type":"noul","noul":0.5}}}'),
                           ("a top-level key", '{"answers":{' + complete + '},"\\ud800":1}')):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                world = World(tmp)
                world.write([row("IDS-1", T0, "発話 QZX")])
                result, net = listed(world, reply=body.encode())
                self.assertEqual(len(net.requests), 1)
                self.assertEqual([item["destinations"] for item in result["unjudged"]], [["unjudged:error"]], name)
                self.assertEqual(world.cached(), [], f"{name}: a reply the app cannot decode was cached")


class ZeroWithAnExponent(unittest.TestCase):
    # Not in the shared fixture: the app's JSONDecoder rejects 0e5, 0E5 and 0.000e5 yet reads 0e-5 and 0.0e1, so the
    # script reads every zero with a nonzero digit as unreadable, which errs to asking again.
    def test_zero_the_app_may_not_read_is_no_reply(self):
        for literal in ("0e5", "0E5", "0.000e5", "-0.0e5", "0e-5"):
            with self.subTest(literal), tempfile.TemporaryDirectory() as tmp:
                world = World(tmp)
                world.write([row("IDS-1", T0, "発話 QZX")])
                body = ",".join(f'"{q}":{{"type":"noul","noul":{literal if q == "needs_local" else v}}}'
                                for q, v in answers().items())
                result, _ = listed(world, reply=('{"answers":{' + body + "}}").encode())
                self.assertEqual([item["destinations"] for item in result["unjudged"]], [["unjudged:error"]], literal)

    def test_plain_zero_is_read(self):
        for literal in ("0", "0.0", "-0.0", "0.0e0"):
            with self.subTest(literal), tempfile.TemporaryDirectory() as tmp:
                world = World(tmp)
                world.write([row("IDS-1", T0, "発話 QZX")])
                body = ",".join(f'"{q}":{{"type":"noul","noul":{literal if q == "needs_local" else v}}}'
                                for q, v in answers().items())
                result, _ = listed(world, reply=('{"answers":{' + body + "}}").encode())
                self.assertEqual(len(result["thoughts"]), 1, literal)


class LabelReadsTheCacheLikeList(unittest.TestCase):
    def test_label_does_not_observe_a_line_list_asked_again(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = seeded(tmp)
            line = json.loads(line_text(world))
            del line["answers"]["keep_note"]
            write_lines(world, json.dumps(line))
            result, net = listed(world, reply=urllib.error.URLError("down"))
            self.assertEqual([item["destinations"] for item in result["unjudged"]], [["unjudged:error"]])
            saved = json.loads(label(world, "IDS-1", "thought"))
            self.assertIsNone(saved["answers"], "label took answers list would not reuse")
            self.assertEqual(saved["observed"], ["unjudged:no-jev"])

    def test_label_observes_a_line_list_reuses(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = seeded(tmp)
            saved = json.loads(label(world, "IDS-1", "thought"))
            self.assertEqual(saved["answers"], answers(needs_local=0.2))
            self.assertEqual(saved["observed"], ["thought"])


if __name__ == "__main__":
    unittest.main()
