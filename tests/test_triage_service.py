"""TriageService end to end over a stubbed Jev HTTP 200, so a change to the service's own read is caught.

Builds tests/triage_service/main.swift with the real Core sources (the jev-contract set plus TriageRequest, TriageFiles
and TriageService) and runs it. TRIAGE_SOURCES=<copy of Sources/voice-switch> checks a copy (a mutant) instead.
"""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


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


if __name__ == "__main__":
    unittest.main()
