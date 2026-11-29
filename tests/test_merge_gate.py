"""tests/merge_gate.py on scratch repos: each human reason, a pure production change that is auto, and failing closed."""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

TESTS = Path(__file__).resolve().parent
# Why: a git hook exports GIT_DIR and friends; inherited, they would point the scratch commits at the real repo.
ENV = {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")}, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
       "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid", "GIT_CONFIG_NOSYSTEM": "1"}

BASE_FILES = {
    "Sources/voice-switch/App.swift": "let a = 1\n",
    "tests/test_old.py": "x = 1\n",
    "tests/lint/ruff-baseline.txt": "# ruff 0.14.9\nscripts/a.py:E501:long:x\nscripts/b.py:E501:long:y\n",
    "docs/renewal-2026-11-29/TODO.md": "todo\n",
    "README.md": "readme\n",
}


class Repo:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.git("init", "-q", "-b", "main")
        for name in ("merge_gate.py", "diff_rules.sh", "boundary_entries.py"):
            shutil.copy(TESTS / name, self.path(f"tests/{name}"))
        for name, text in BASE_FILES.items():
            self.write(name, text)
        self.commit("base")
        self.git("switch", "-q", "-c", "pr")

    def path(self, name: str) -> Path:
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        return p

    def write(self, name: str, text: str) -> None:
        self.path(name).write_text(text, encoding="utf-8")

    def git(self, *args: str) -> None:
        subprocess.run(["git", "-c", "commit.gpgsign=false", *args], cwd=self.root, env=ENV, check=True, capture_output=True)

    def commit(self, message: str) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", message)

    def gate(self, base: str = "main") -> tuple[int, str]:
        run = subprocess.run([sys.executable, "tests/merge_gate.py", base], cwd=self.root, env=ENV, capture_output=True, text=True, check=False)
        return run.returncode, run.stdout.strip()


class MergeGate(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Repo(Path(self.tmp.name))

    def assertHuman(self, reason: str) -> None:
        code, line = self.repo.gate()
        self.assertEqual(code, 1, line)
        self.assertTrue(line.startswith("human: "), line)
        self.assertIn(reason, line)

    def assertAuto(self) -> None:
        code, line = self.repo.gate()
        self.assertEqual(code, 0, line)
        self.assertTrue(line.startswith("auto: "), line)

    def test_production_change_with_a_new_test_is_auto(self) -> None:
        self.repo.write("Sources/voice-switch/App.swift", "let a = 2\n")
        self.repo.write("tests/test_new.py", "y = 1\n")
        self.repo.commit("prod")
        self.assertAuto()

    def test_modified_check_file(self) -> None:
        self.repo.write("tests/test_old.py", "x = 2\n")
        self.repo.commit("check")
        self.assertHuman("existing check file modified or deleted (tests/test_old.py)")

    def test_deleted_or_renamed_check_file(self) -> None:
        self.repo.git("mv", "tests/test_old.py", "tests/test_renamed.py")
        self.repo.commit("rename")
        self.assertHuman("existing check file modified or deleted (tests/test_old.py)")

    def test_baseline_gaining_lines(self) -> None:
        self.repo.write("tests/lint/ruff-baseline.txt", BASE_FILES["tests/lint/ruff-baseline.txt"] + "scripts/c.py:E501:long:z\n")
        self.repo.commit("baseline")
        self.assertHuman("lint baseline gains lines (tests/lint/ruff-baseline.txt)")

    def test_baseline_losing_lines_with_the_fix_is_auto(self) -> None:
        self.repo.write("tests/lint/ruff-baseline.txt", "# ruff 0.14.9\nscripts/a.py:E501:long:x\n")
        self.repo.write("Sources/voice-switch/App.swift", "let a = 3\n")
        self.repo.commit("fix a diagnostic")
        self.assertAuto()

    def test_dependency_and_ci_surface(self) -> None:
        for name in ("Package.swift", "Vendor/onnx/LICENSE", "dotnet/VoiceSwitch.Windows/VoiceSwitch.Windows.csproj", ".github/workflows/macos.yml"):
            with self.subTest(name=name):
                self.setUp()
                self.repo.write(name, "x\n")
                self.repo.commit("dependency")
                self.assertHuman(f"dependency or CI surface changed ({name})")

    def test_rule_documents(self) -> None:
        for name in ("docs/renewal-2026-11-29/TODO.md", "CLAUDE.md"):
            with self.subTest(name=name):
                self.setUp()
                self.repo.write(name, "changed\n")
                self.repo.commit("rules")
                self.assertHuman(f"rule document changed (docs/renewal-*, CLAUDE.md) ({name})")

    def test_diff_rules_failure(self) -> None:
        self.repo.write("Sources/voice-switch/App.swift", "let a = 4\n")
        self.repo.write("tests/test_old.py", "x = 4\n")
        self.repo.commit("prod and check together")
        self.assertHuman("diff_rules fails (FAIL ")

    def test_boundary_registry_change(self) -> None:
        registry = self.repo.path("tests/boundary_entries.py")
        text = registry.read_text(encoding="utf-8")
        registry.write_text(text.replace("SWIFT_DECODERS = {", 'SWIFT_DECODERS = {\n    "New.swift:New.read": "a new decoder",', 1), encoding="utf-8")
        self.repo.commit("registry")
        self.assertHuman("boundary registry changed (tests/boundary_entries.py: SWIFT_DECODERS)")

    def test_base_that_moved_on_is_not_counted(self) -> None:
        self.repo.write("Sources/voice-switch/App.swift", "let a = 5\n")
        self.repo.commit("prod")
        self.repo.git("switch", "-q", "main")
        self.repo.write("tests/test_old.py", "x = 5\n")
        self.repo.commit("main moved on")
        self.repo.git("switch", "-q", "pr")
        self.assertAuto()

    def test_unknown_base_fails_closed(self) -> None:
        code, line = self.repo.gate("no-such-ref")
        self.assertEqual(code, 1, line)
        self.assertTrue(line.startswith("human: merge gate could not judge"), line)


if __name__ == "__main__":
    unittest.main()
