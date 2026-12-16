"""The hang watchdog relaunches a frozen app, and stops relaunching when coreaudiod itself is stuck (2026-12-16)."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MAIN = """
func expect(_ hung: UInt64, _ healthy: UInt64, _ relaunches: Int, _ asked: Bool, _ want: HangAction, line: Int = #line) {
    let got = hangAction(hungSeconds: hung, healthySeconds: healthy, relaunches: relaunches, asked: asked)
    precondition(got == want, "line \\(line): \\(got), want \\(want)")
}
expect(19, 0, 0, false, .none)
expect(20, 0, 0, false, .relaunch(count: 1))
expect(20, 0, 1, false, .relaunch(count: 2))
expect(20, 0, 2, false, .askUser)
expect(20, 59, 2, false, .askUser)
expect(20, 60, 2, false, .relaunch(count: 1))
expect(500, 0, 2, true, .none)
expect(0, 0, 2, true, .relaunch(count: 0))
"""


@unittest.skipUnless(shutil.which("swiftc"), "needs swiftc")
class HangWatchdog(unittest.TestCase):
    def test_decisions(self):
        with tempfile.TemporaryDirectory() as work:
            main = Path(work) / "main.swift"
            main.write_text(MAIN, encoding="utf-8")
            binary = Path(work) / "hang"
            policy = ROOT / "Sources/voice-switch/ListeningPolicy.swift"
            subprocess.run(["swiftc", str(policy), str(main), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

    def test_watchdog_runs_before_the_first_coreaudio_call(self):
        app = (ROOT / "Sources/voice-switch/MacApp.swift").read_text(encoding="utf-8")
        init = app[app.index("    init(config: ConfigFile, journalFallback") :]
        self.assertLess(init.index("Listener.watchStart()"), init.index("AudioObjectAddPropertyListenerBlock"))


if __name__ == "__main__":
    unittest.main()
