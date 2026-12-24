"""The undoable stop: every event order through the Swift types, and the TLA+ model with each fault it must catch."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / ".claude/skills/verify-stop-word/StopHold.tla"
FAULTS = {"none": None, "lose": "Whole", "stale": "Whole", "loud": "OnlyWordsUndo", "late": "NoPasteAfterWords",
          "once": "Stops", "drop": "Stops", "behind": "Listened", "anyvoice": "OnlyUserStops"}


class StopHold(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "MacDictationSession is macOS only")
    def test_every_order(self) -> None:
        with tempfile.TemporaryDirectory() as work:
            binary = f"{work}/stop-hold"
            subprocess.run([sys.executable, "tests/core_sources.py", "mac-dictation-session", "Sources/voice-switch", "swiftc", "-O",
                            "-module-name", "voice_switch", "-package-name", "voice-switch", "tests/macos/StopHold/main.swift", "-o", binary],
                           cwd=ROOT, check=True)
            run = subprocess.run([binary], capture_output=True, text=True, check=False)
        self.assertEqual(run.returncode, 0, run.stdout)

    @unittest.skipUnless(shutil.which("everystate"), "everystate is not installed")
    def test_model(self) -> None:
        config = MODEL.with_suffix(".cfg").read_text(encoding="utf-8")
        for fault, broken in FAULTS.items():
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as work:
                cfg = Path(work) / "StopHold.cfg"
                cfg.write_text(config.replace('"none"', f'"{fault}"'), encoding="utf-8")
                # -deadlock turns the deadlock check off: a fault that hangs must be caught by Stops itself.
                quiet = ["-deadlock"] if broken == "Stops" else []
                run = subprocess.run(["everystate", "-json", *quiet, "-config", cfg, MODEL], capture_output=True, text=True, check=False)
                result = json.loads(run.stdout)
                self.assertEqual((result["status"] == "ok", result.get("name")), (broken is None, broken), run.stdout[:400])


if __name__ == "__main__":
    unittest.main()
