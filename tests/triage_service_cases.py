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
            run = subprocess.run([str(binary), str(ROOT / "Resources/triage_questions.json")],
                                 capture_output=True, text=True, timeout=120, check=False, env={**os.environ, "TMPDIR": work})
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            homes = [line.removeprefix("cache-shared home ") for line in run.stdout.splitlines()
                     if line.startswith("cache-shared home ")]
            self.assertEqual(len(homes), 1, run.stdout)
            self.cli_reuses(Path(homes[0]))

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
