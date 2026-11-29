"""Real writer output read by the real reader: scripts/journal_triage.journal_rows lists each case of
tests/journal/contract.json exactly when the table says, so a writer-only rename of a key the reader needs fails here.

python3 tests/test_journal_contract.py <journal.jsonl> checks a journal another writer produced (tests/journal/Program.cs).
"""

import importlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "tests/journal/contract.json"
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
