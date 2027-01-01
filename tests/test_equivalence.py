"""equivalence.py must find the CLI modes, or it runs no CLI probe and calls a commit different from itself."""

from pathlib import Path
import tempfile
import unittest

import equivalence

ENUM = """private enum CLIMode: String, CaseIterable {
    case check = "--check"
    case hudLabels = "--hud-labels"
}
switch mode {
case .check?:
    exit(0)
case nil:
    break
}
"""
STRINGS = """let mode = args.first.flatMap { ["--check", "--hud-labels"].contains($0) ? $0 : nil }
if mode == "--check" { exit(0) }
"""


class ModeList(unittest.TestCase):
    def test_both_ways_to_write_the_dispatch_give_the_same_modes_and_handlers(self):
        for source in (ENUM, STRINGS):
            with self.subTest(source=source), tempfile.TemporaryDirectory() as tmp:
                main = Path(tmp, equivalence.SWIFT, "main.swift")
                main.parent.mkdir(parents=True)
                main.write_text(source)
                self.assertEqual(equivalence.mode_list(Path(tmp)), (["--check", "--hud-labels"], {"--check"}))

    def test_every_probe_is_a_handled_mode_of_the_current_app(self):
        modes, handlers = equivalence.mode_list(equivalence.ROOT)
        self.assertEqual(set(equivalence.CLI_PROBES) - (set(modes) & handlers), set())


if __name__ == "__main__":
    unittest.main()
