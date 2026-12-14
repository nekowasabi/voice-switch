import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class PlaybackEchoOverlap(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is unavailable")
    def test_output_change_and_quiet_speech(self):
        with tempfile.TemporaryDirectory() as work:
            binary = Path(work, "echo-overlap")
            subprocess.run(
                [sys.executable, "tests/core_sources.py", "playback-echo", "Sources/voice-switch",
                 "swiftc", "-O", "-package-name", "voice_switch",
                 "tests/macos/PlaybackEchoOverlap/main.swift", "-o", binary],
                cwd=ROOT, check=True,
            )
            subprocess.run([binary], check=True)


if __name__ == "__main__":
    unittest.main()
