"""The triage CLI lists a wake action that failed before anything was sent, once, by its history row.

The app journals a wake action as delivery action before it runs, and appends a second row for the same id with
delivery history only when the action failed before anything left the machine (DictationHistory.reopenForTriage).
"""
import tempfile
import unittest

from test_journal_triage import T0, World, answers, listed, row, rows_of


class ReopenedAction(unittest.TestCase):
    def test_action_then_history_is_listed_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = World(tmp)
            world.write([row("IDS-a", T0, "請求書を送って QZX", delivery="action"),
                         row("IDS-a", T0, "請求書を送って QZX", delivery="history")])
            result, net = listed(world, reply=answers())
            self.assertEqual([item["id"] for _, item in rows_of(result)], ["IDS-a"], "T6 listed once")
            self.assertEqual(len(net.requests), 1, "T1 one Jev request")
            self.assertNotIn("previous", net.states()[0], "C7 the action row is not its own previous")

    def test_action_alone_stays_unlisted(self):
        with tempfile.TemporaryDirectory() as tmp:
            world = World(tmp)
            world.write([row("IDS-a", T0, "請求書を送って QZX", delivery="action")])
            result, net = listed(world, reply=answers())
            self.assertEqual(rows_of(result), [], "T6 a sent action is not listed")
            self.assertEqual(net.requests, [], "T1 no Jev request")


if __name__ == "__main__":
    unittest.main()
