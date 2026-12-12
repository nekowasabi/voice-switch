"""The triage cache holds only complete answers: the table and both gates (TriageClassifier.complete, #113).

Drives the real scripts/journal_triage.py through main() with HTTP replaced, as tests/test_journal_triage.py does. A
cache line missing a gate, or holding a gate that is not a finite number, is asked again and rewritten; a complete one
is reused without a request. A reply with NaN or Infinity anywhere is no reply: the row is unjudged:error and nothing
is cached.
"""
import json
import tempfile
import unittest

from test_journal_triage import DAY, T0, World, answers, listed, row, rows_of


def cache_line(world):
    lines = [json.loads(line) for line in world.cached()]
    assert len(lines) == 1, f"one cache line expected, got {len(lines)}"
    return lines[0]


def rewrite_answers(world, change):
    line = cache_line(world)
    change(line["answers"])
    path = world.cache / "private" / f"{DAY}.jsonl"
    path.write_text(json.dumps(line) + "\n", encoding="utf-8")  # json.dumps writes NaN as the app's old cache could


class CacheGates(unittest.TestCase):
    def seeded(self, tmp):
        world = World(tmp)
        world.write([row("IDS-1", T0, "発話 QZX")])
        _, net = listed(world, reply=answers(needs_local=0.2))
        self.assertEqual(len(net.requests), 1)
        return world

    def test_complete_cache_line_is_reused(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = self.seeded(tmp)
            _, net = listed(world, reply=answers(needs_local=0.9))
            self.assertEqual(net.requests, [], "a complete cache line was asked again")
            self.assertEqual(cache_line(world)["answers"]["needs_local"], 0.2)

    def test_cache_line_without_a_gate_is_asked_again(self):
        for name, change in (("needs_local left out", lambda a: a.pop("needs_local")),
                             ("keep_note left out", lambda a: a.pop("keep_note")),
                             ("needs_local NaN", lambda a: a.update(needs_local=float("nan"))),
                             ("needs_local below zero", lambda a: a.update(needs_local=-0.01)),
                             ("keep_note above one", lambda a: a.update(keep_note=1.01)),
                             ("keep_note a string", lambda a: a.update(keep_note="0.5"))):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                world = self.seeded(tmp)
                rewrite_answers(world, change)
                _, net = listed(world, reply=answers(needs_local=0.9))
                self.assertEqual(len(net.requests), 1, f"{name}: the cache line stood in for an answer")
                self.assertEqual(cache_line(world)["answers"], answers(needs_local=0.9), f"{name}: cache not rewritten")
                _, net = listed(world, reply=answers())
                self.assertEqual(net.requests, [], f"{name}: the rewritten line was asked again")

    def test_gate_probabilities_include_zero_and_one_only_within_range(self):
        for gate in ("needs_local", "keep_note"):
            for value in (-0.01, 0, 1, 1.01):
                with self.subTest(gate=gate, value=value), tempfile.TemporaryDirectory() as tmp:
                    world = World(tmp)
                    world.write([row("IDS-1", T0, "発話 QZX")])
                    result, _ = listed(world, reply=answers(**{gate: value}))
                    [item] = [item for _, item in rows_of(result)]
                    if value in (0, 1):
                        self.assertEqual(item["destinations"], ["thought"])
                        self.assertEqual(cache_line(world)["answers"][gate], value)
                    else:
                        self.assertEqual(item["destinations"], ["unjudged:error"])
                        self.assertEqual(world.cached(), [])

    def test_non_finite_reply_is_no_reply(self):
        complete = ",".join(f'"{q}":{{"type":"noul","noul":{v}}}' for q, v in answers().items())
        for name, body in (("NaN gate", complete.replace('"needs_local":{"type":"noul","noul":0.05}',
                                                         '"needs_local":{"type":"noul","noul":NaN}')),
                           ("Infinity unasked", complete + ',"verify_route":{"type":"noul","noul":Infinity}'),
                           ("1e999 unasked", complete + ',"verify_route":{"type":"noul","noul":1e999}')):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                world = World(tmp)
                world.write([row("IDS-1", T0, "発話 QZX")])
                result, net = listed(world, reply=('{"answers":{' + body + "}}").encode())
                self.assertEqual(len(net.requests), 1)
                self.assertEqual([item["destinations"] for _, item in rows_of(result)], [["unjudged:error"]], name)
                self.assertEqual(world.cached(), [], f"{name}: a reply that is no reply was cached")


if __name__ == "__main__":
    unittest.main()
