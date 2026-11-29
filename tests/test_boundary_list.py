"""The boundary list check fails on each kind of drift and passes on the committed doc."""

import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_list as b

# Built at run time: a path written in this file would count as run (hop 4 reads the discovered test files).
UNRUN = ["/".join(p) for p in (("tests", "equivalence.py"), (".claude", "skills", "verify-voice-switch-mac"))]
TICK = chr(96)
# A small doc of its own, so these tests keep passing when the real list changes.
GOOD = "\n".join([
    "| # | 境界 | 型にする入口 | 守る検査 | 手で走らせる検査 |",
    "|---|---|---|---|---|",
    f"| 1 | 例 | {TICK}tests/boundary_entries.py:check{TICK} | {TICK}tests/boundary_entries.py{TICK} | なし |",
    "",
    "## 既知の問題",
    "",
    "- 済み（#106）: 直った。",
    "- 未解決（残り）: まだ。",
    "",
])


class Broken(unittest.TestCase):
    def run_on(self, text):
        with tempfile.TemporaryDirectory() as tmp:
            doc = Path(tmp) / "boundaries.md"
            doc.write_text(text, encoding="utf-8")
            err = io.StringIO()
            with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
                code = b.check(doc)
        return code, err.getvalue()

    def broken(self, old, new):
        self.assertIn(old, GOOD)
        return self.run_on(GOOD.replace(old, new, 1))

    def test_fixture_passes(self):
        self.assertEqual(self.run_on(GOOD), (0, ""))

    def test_missing_check_path(self):
        code, err = self.broken(f"{TICK}tests/boundary_entries.py{TICK} |", f"{TICK}tests/gone.py{TICK} |")
        self.assertEqual(code, 1)
        self.assertIn("(a) check tests/gone.py does not exist", err)

    def test_flag_in_a_check_cell_is_not_a_path(self):
        code, err = self.broken("| なし |", f"| {TICK}--check{TICK} |")
        self.assertEqual(code, 1)
        self.assertIn("(a) check --check does not exist", err)

    def test_check_nothing_runs(self):
        code, err = self.broken(f"{TICK}tests/boundary_entries.py{TICK} |", f"{TICK}{UNRUN[0]}{TICK} |")
        self.assertEqual(code, 1)
        self.assertIn(f"(b) check {UNRUN[0]} is not run", err)

    def test_a_manual_check_only_has_to_exist(self):
        self.assertEqual(self.broken("| なし |", f"| {TICK}{UNRUN[0]}{TICK} |")[0], 0)

    def test_missing_entry_function(self):
        code, err = self.broken("boundary_entries.py:check", "boundary_entries.py:checks")
        self.assertEqual(code, 1)
        self.assertIn("(c) typed entry tests/boundary_entries.py:checks does not exist", err)

    def test_row_without_entry(self):
        code, err = self.broken(f"{TICK}tests/boundary_entries.py:check{TICK}", "なし")
        self.assertEqual(code, 1)
        self.assertIn("(c) no typed entry named", err)

    def test_issue_without_status(self):
        code, err = self.broken("- 未解決（残り）:", "- まだ:")
        self.assertEqual(code, 1)
        self.assertIn("(d) known issue without", err)

    def test_fixed_needs_a_pr_number(self):
        code, err = self.broken("- 済み（#106）:", "- 済み:")
        self.assertEqual(code, 1)
        self.assertIn("(d)", err)


class Reach(unittest.TestCase):
    paths = b.reached()

    def test_what_runs_is_reached(self):
        for check in ("tests/test_jev_contract.py",  # unittest discover
                      "dotnet/VoiceSwitch.Windows.Tests/TrayRunEndTests.cs",  # a .cs under a run .csproj
                      ".claude/skills/verify-journal-append",  # a skill folder whose script check.sh runs
                      "tests/triage/main.swift"):  # one hop through tests/triage/run.sh
            self.assertTrue(b.reachable(check, self.paths), check)

    def test_what_nothing_runs_is_not(self):
        for check in UNRUN:
            self.assertFalse(b.reachable(check, self.paths), check)

    def test_comments_are_not_commands(self):
        self.assertFalse(any(line.lstrip().startswith("#") for line in b.commands()))


class Entries(unittest.TestCase):
    def test_each_language(self):
        for cell in ("scripts/journal_triage.py:ask_jev", "Sources/voice-switch/TriageService.swift:TriageService.questions",
                     "dotnet/VoiceSwitch.Windows/Tray/TrayRuntimeSupervisor.cs:TrayRuntimeSupervisor.RunEnded"):
            self.assertTrue(b.entry_exists(cell), cell)
        for cell in ("scripts/journal_triage.py:nope", "Sources/voice-switch/HudView.swift:HudView.hudView",
                     "dotnet/VoiceSwitch.Windows.Core/PaneRoute.cs:Nope.ParseJevPick", "README.md:x"):
            self.assertFalse(b.entry_exists(cell), cell)


class Tree(unittest.TestCase):
    def test_today_passes(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(b.check(), 0)


if __name__ == "__main__":
    unittest.main()
