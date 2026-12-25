"""Real writer output read by the real reader: scripts/journal_triage.journal_rows lists each case of
tests/journal/contract.json exactly when the table says, so a writer-only rename of a key the reader needs fails here.

python3 tests/test_journal_contract.py <journal.jsonl> checks a journal another writer produced (tests/journal/Program.cs).
"""

import importlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "tests/journal/contract.json"
ITEMS = ROOT / ".cursor/skills/verify-dictation-journal/items.md"
sys.path.insert(0, str(ROOT / "scripts"))
journal_triage = importlib.import_module("journal_triage")


def outcomes(journal):
    """Appends the literal rows to a writer's journal file and returns {case id: (listed, wanted)}."""
    cases = json.loads(CONTRACT.read_text(encoding="utf-8"))["cases"]
    # r+, not a: a wrong path must fail instead of becoming a new file of literal rows only.
    with open(journal, "r+", encoding="utf-8", newline="\n") as out:
        out.seek(0, 2)
        out.writelines(case["line"] + "\n" for case in cases if "line" in case)
    listed = {row.text for row in journal_triage.journal_rows(Path(journal), None) if row}
    return {case["id"]: (case["id"] in listed, case["listed"]) for case in cases}


def unmapped(csharp, swift, items):
    """Ids the journal harnesses print that items.md does not have: the C# ones as an item, the Swift ones by name."""
    entries = set(re.findall(r"^- id: (\S+)$", items, re.M))
    named = entries | set(re.findall(r"`([a-z0-9-]+)`", items))
    return (sorted(set(re.findall(r'\b(?:Run|Skip)\("([a-z0-9-]+)"', csharp)) - entries),
            sorted(set(re.findall(r'\bpass\("([a-z0-9-]+)"\)', swift)) - named))


class JournalItems(unittest.TestCase):
    # Why: wsl-share (a358f7f), delivery-noted (c6be38c) and journal-contract (01079c6) ran for weeks with no entry in the map.
    def test_every_harness_id_is_in_the_verification_map(self):
        harness = [(ROOT / "tests/journal" / name).read_text(encoding="utf-8") for name in ("Program.cs", "main.swift")]
        items, inside = unmapped(*harness, ITEMS.read_text(encoding="utf-8"))
        where = ITEMS.relative_to(ROOT)
        self.assertEqual(items, [], f"add '- id: <id>' with spec and pass to {where}, and the id to one of its features/*.md")
        self.assertEqual(inside, [], f"name these in the swift-harness item of {where}")


class SwiftWriterContract(unittest.TestCase):
    def test_triage_lists_swift_rows_as_the_contract_says(self):
        if shutil.which("swiftc") is None:
            self.skipTest("swiftc not found: the Swift writer builds on macOS only")
        with tempfile.TemporaryDirectory() as work:
            binary = Path(work, "journal")
            subprocess.run(
                [sys.executable, ROOT / "tests/core_sources.py", "journal", ROOT / "Sources/voice-switch",
                 "swiftc", "-module-name", "voice_switch", "-module-cache-path", Path(work, "mc"),
                 ROOT / "tests/journal/main.swift", "-o", binary],
                check=True,
            )
            subprocess.run([binary, ROOT, Path(work, "scratch"), CONTRACT], check=True)
            [journal] = Path(work, "scratch/contract").glob("*.jsonl")
            for case, (listed, wanted) in outcomes(journal).items():
                with self.subTest(case):
                    self.assertEqual(listed, wanted, f"{case}: journal_triage lists it {listed}, contract.json says {wanted}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        unittest.main()
    results = outcomes(sys.argv[1])
    for case, (listed, wanted) in results.items():
        print(f"{'PASS' if listed == wanted else 'FAIL'} {case} listed={listed} wanted={wanted}")
    raise SystemExit(0 if all(listed == wanted for listed, wanted in results.values()) else 1)
