"""Run J1 with synthetic Jev responses and a recording-only action executor."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    src = Path(os.environ.get("TRIAGE_SOURCES", root / "Sources/voice-switch"))
    with tempfile.TemporaryDirectory(prefix="triage-muse-") as work:
        env = {**os.environ, "HOME": work, "TMPDIR": work}
        for key in ("TYPESAFE_API_KEY", "JEV_API_KEY"):
            env.pop(key, None)
        binary = Path(work) / "triage-muse"
        subprocess.run([
            sys.executable, "tests/core_sources.py", "jev-contract", src, "swiftc",
            "-module-name", "voice_switch", "-module-cache-path", Path(work) / "mc",
            "-o", binary, "tests/triage_muse/main.swift",
            *(src / f"{name}.swift" for name in ("TriageRequest", "TriageFiles", "TriageService")),
        ], cwd=root, env=env, check=True, timeout=300)
        subprocess.run([binary], cwd=root, env=env, check=True, timeout=120)
