"""Jev contract: each client's real encoder and decoder against tests/parity/fixtures/jev_contract.json.

Python drives journal_triage.ask_jev with urlopen replaced. Swift builds tests/jev_contract/main.swift with the real
PaneRoute.swift (skipped without swiftc). C# reads the same file in dotnet/VoiceSwitch.Windows.Tests.
"""
import contextlib
import importlib.util
import io
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
FIXTURE_PATH = ROOT / "tests/parity/fixtures/jev_contract.json"
FIXTURE = json.loads(FIXTURE_PATH.read_text(encoding="utf-8"))
ENDPOINT = "https://api.typesafe.ai/v1/systemone"

spec = importlib.util.spec_from_file_location("journal_triage_contract", ROOT / "scripts/journal_triage.py")
triage = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = triage  # dataclasses look their module up here
spec.loader.exec_module(triage)


def python_answers(answers):
    """What ask_jev returns for these typed answers: the Noul probabilities, once every table question has one."""
    asked = (*triage.QUESTION_IDS, *triage.GATE_IDS)
    noul = {qid: answer["noul"] for qid, answer in answers.items() if "noul" in answer and qid in asked}
    return noul if all(qid in noul for qid in triage.QUESTION_IDS) else None


class JevContract(unittest.TestCase):
    def ask(self, reply, state=None, questions=None):
        sent = []

        def urlopen(request, timeout=None):
            sent.append((request, timeout))
            return io.BytesIO(reply)

        try:
            with mock.patch.object(triage.urllib.request, "urlopen", urlopen), \
                    contextlib.redirect_stderr(io.StringIO()):
                answers = triage.ask_jev("k-contract", state or {}, questions or {})
        finally:
            triage.jev_failures.clear()
        return answers, sent

    def test_python_request(self):
        rows = [row for row in FIXTURE["requests"] if row["kind"] == "triage"]
        self.assertTrue(rows)
        for row in rows:
            _, sent = self.ask(b"{}", row["state"], row["questions"])
            request, timeout = sent[0]
            self.assertEqual((request.full_url, request.get_method(), timeout), (ENDPOINT, "POST", 10), row["name"])
            self.assertEqual(json.loads(request.data), row["body"], row["name"])

    def test_python_response(self):
        for row in FIXTURE["responses"]:
            answers, _ = self.ask(row["body"].encode("utf-8"))
            self.assertEqual(answers, python_answers(row["answers"]), row["name"])

    def test_swift(self):
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("swiftc is unavailable")
        with tempfile.TemporaryDirectory(prefix="jev-contract-") as work:
            binary = Path(work) / "jev-contract"
            subprocess.run(
                [sys.executable, str(ROOT / "tests/core_sources.py"), "segmenter", str(ROOT / "Sources/voice-switch"),
                 swiftc, "-module-name", "voice_switch", "-module-cache-path", str(Path(work) / "mc"),
                 "-o", str(binary), str(ROOT / "tests/jev_contract/main.swift")],
                check=True, cwd=ROOT, timeout=300,
            )
            run = subprocess.run([str(binary), str(FIXTURE_PATH)], capture_output=True, text=True, timeout=60, check=False)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == "__main__":
    unittest.main()
