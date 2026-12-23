"""TriageService end to end over a stubbed Jev HTTP 200, so a change to the service's own read is caught.

Builds tests/triage_service/main.swift with the real Core sources (the jev-contract set plus TriageRequest, TriageFiles
and TriageService) and runs it. TRIAGE_SOURCES=<copy of Sources/voice-switch> checks a copy (a mutant) instead.
Then scripts/journal_triage.py (default, with context) reads the cache row the app wrote and must not ask Jev.
Run as python3 tests/triage_service_cases.py (CI and before a PR): the Swift build takes about 20 s, too long for
unittest discover in tests/check.sh.
"""

import importlib.util
import json
import os
from datetime import datetime
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
import urllib.error

ROOT = Path(__file__).resolve().parents[1]


def helpers():
    """tests/test_journal_triage.py (its HTTP stub and journal rows), loaded by path: tests/ is not a package."""
    spec = importlib.util.spec_from_file_location("journal_triage_helpers", ROOT / "tests/test_journal_triage.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class TriageServiceOverHTTP(unittest.TestCase):
    def test_swift(self):
        swiftc = shutil.which("swiftc")
        if swiftc is None or sys.platform != "darwin":
            self.skipTest("swiftc on macOS is unavailable")
        src = Path(os.environ.get("TRIAGE_SOURCES", ROOT / "Sources/voice-switch"))
        with tempfile.TemporaryDirectory(prefix="triage-service-") as work:
            binary = Path(work) / "triage-service"
            subprocess.run(
                [sys.executable, str(ROOT / "tests/core_sources.py"), "jev-contract", str(src),
                 swiftc, "-module-name", "voice_switch", "-module-cache-path", str(Path(work) / "mc"),
                 "-o", str(binary), str(ROOT / "tests/triage_service/main.swift"),
                 *(str(src / f"{name}.swift") for name in ("TriageRequest", "TriageFiles", "TriageService"))],
                check=True, cwd=ROOT, timeout=300,
            )
            try:
                run = subprocess.run([str(binary), str(ROOT / "Resources/triage_questions.json")],
                                     capture_output=True, text=True, timeout=120, check=False, env={**os.environ, "TMPDIR": work})
            except subprocess.TimeoutExpired as slow:
                # Why: each failing case waits 3 s, so a mutant reaches the limit and its FAIL lines were lost.
                self.fail(f"timed out after 120 s\n{os.fsdecode(slow.stdout or b'')}")
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            homes = [line.removeprefix("cache-shared home ") for line in run.stdout.splitlines()
                     if line.startswith("cache-shared home ")]
            self.assertEqual(len(homes), 1, run.stdout)
            self.cli_reuses(Path(homes[0]))
            self.compare_boundaries(run.stdout)

    def compare_boundaries(self, output):
        """A light route in either direction with no competing work or follow-up checks."""
        module = helpers()
        jt = module.triage
        entry = jt.Utterance(datetime.min, "明日までに下書きを用意して", "ウェイク", None, None)
        observed = {}
        for line in output.splitlines():
            if line.startswith("boundary "):
                _, task, draft, result = line.split()
                observed[int(task), int(draft)] = result
        scores = [*range(24, 32), *range(44, 52), *range(54, 62), *range(69, 72), *range(84, 87), *range(94, 97)]
        if os.environ.get("CHECK_FULL") == "1":
            scores = range(101)
        self.assertEqual(set(observed), {(t, d) for t in scores for d in scores})
        mismatches = []
        for (task, draft), sent in observed.items():
            high, low = max(task, draft), min(task, draft)
            if high < 70:
                clear = high >= 55 and low <= 30 and high - low >= 30
            else:
                clear = low <= 30 or (low < 50 and high - low >= 25) or (high >= 85 and high - low >= 15)
            want = ("route:self_task" if task > draft else "route:write_text") if clear else "review"
            answers = module.answers(wants_action=0.95, kind_self_task=task / 100, kind_write_text=draft / 100)
            row = (entry, "mac", jt.decide(answers, {}), answers)
            predicted = jt.outcome(row, exact_kind=True)
            if sent != want or predicted != want:
                mismatches.append((task, draft, want, sent, predicted))
        self.assertEqual(mismatches, [], "task, draft, expected, app, offline")
        print(f"PASS {len(observed)} task/draft score pairs (integer rule, Swift service and offline gates)")

    def cli_reuses(self, home):
        """The CLI lists the app's cached row as the request it is, with Jev down and never asked."""
        jt = helpers()
        [day] = (home / "Library/Caches/voice-switch/triage/journal").glob("*.jsonl")
        [cached] = [json.loads(line) for line in day.read_text(encoding="utf-8").splitlines()]
        journal = home / "journal"
        journal.mkdir(exist_ok=True)
        when = datetime.fromisoformat(f"{day.stem}T12:00:00.000+09:00")
        (journal / day.name).write_text(jt.row(cached["id"], when, "画面を明るくして") + "\n", encoding="utf-8")
        config = home / ".config/voice-switch/config.json"
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text(json.dumps({"dictation": {"journalDir": str(journal)}}), encoding="utf-8")
        code, stdout, net = jt.run(SimpleNamespace(home=home), ["list", day.stem, "--root", str(journal)],
                                   reply=urllib.error.URLError("down"))
        self.assertEqual(code, 0, stdout)
        self.assertEqual(len(net.requests), 0, "the CLI asked Jev again for the row the app cached")
        listed = [item["destinations"] for item in json.loads(stdout)["actions"]]
        self.assertEqual(listed, [["action:computer_change"]], stdout)


if __name__ == "__main__":
    unittest.main()
