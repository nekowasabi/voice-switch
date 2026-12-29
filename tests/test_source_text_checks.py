"""Checks that search product source for text break when code is only reworded (abef426, fd10d25, b97d977) and pass when
behavior breaks (7a3bbfd deleted one). They may not grow: each check file keeps at most the count recorded here."""

from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHECKS = re.compile(r"^(tests/|\.claude/skills/verify-|scripts/[^/]*proof\.py$).*\.(py|sh)$|^scripts/[^/]*proof\.py$")
PRODUCT = re.compile(r"Sources/voice-switch|dotnet/VoiceSwitch\.Windows|\.(swift|cs)[\"']")
READS = re.compile(r"read_text\(|\bopen\(")
PYTHON = re.compile(r"[\"'] (not )?in [a-z_]+|\bneedle (not )?in |\bre\.(search|findall|finditer|match)\(")
SHELL = re.compile(r"\b(grep|rg)\b.*(Sources/voice-switch|dotnet/VoiceSwitch)")
# Why: these parse declarations or their own output; they do not judge how product code is worded.
PARSERS = {"tests/boundary_entries.py", "tests/boundary_list.py", "tests/equivalence.py", "tests/test_journal_contract.py",
           "tests/test_skill_names.py",  # judges the skills' text, not the code
           "tests/voice-control/check.py", ".claude/skills/verify-realtime/verify.py", ".claude/skills/verify-stop-word/verify.py"}
BASELINE = {
    ".claude/skills/verify-action-wake-latency/verify.sh": 6,
    ".claude/skills/verify-autowake-mic-parity/check.sh": 8,
    ".claude/skills/verify-hud-blip/order.py": 3,
    ".claude/skills/verify-voice-switch-grokbot/swift_mirror.py": 1,
    ".claude/skills/verify-voice-switch-grokbot/verify.sh": 2,
    ".claude/skills/verify-voice-switch-mac/hud-names.sh": 1,
    "scripts/pane_route_proof.py": 42,
    "scripts/superwhisper_mode_proof.py": 8,
    "tests/parity/run_parity.py": 14,
    "tests/test_realtime_frame_budget.py": 3,
    "tests/url-actions/run.py": 27,
}


def counts(root: Path) -> dict[str, int]:
    files = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard"], cwd=root,
                           capture_output=True, text=True, check=True).stdout.splitlines()
    found = {}
    for path in files:
        if not CHECKS.match(path) or path in PARSERS or path == "tests/test_source_text_checks.py" or not (root / path).exists():
            continue
        text = (root / path).read_text(encoding="utf-8")
        reads = PRODUCT.search(text) and READS.search(text)
        n = sum(bool(SHELL.search(line) or (reads and PYTHON.search(line))) for line in text.splitlines())
        if n:
            found[path] = n
    return found


def drift(found: dict[str, int], baseline: dict[str, int]) -> list[str]:
    return [f"{path}: {found.get(path, 0)} source-text checks, recorded {baseline.get(path, 0)}"
            for path in sorted({*found, *baseline}) if found.get(path, 0) != baseline.get(path, 0)]


class SourceTextChecks(unittest.TestCase):
    def test_source_text_checks_do_not_grow(self) -> None:
        self.assertEqual(drift(counts(ROOT), BASELINE), [], "over: compile the Swift type and check its behavior as "
                         "tests/macos/*/run.sh does (a line a model rests on goes in anchors.tsv); under: lower BASELINE here")


if __name__ == "__main__":
    unittest.main()
