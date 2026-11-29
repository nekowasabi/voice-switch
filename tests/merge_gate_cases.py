"""tests/merge_gate.py and tests/diff_rules.sh on scratch repos: each human reason, a pure production change that
is auto, the ways a change once hid from the gate (one test per reproduced hole), and failing closed."""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

TESTS = Path(__file__).resolve().parent
# Why: a git hook exports GIT_DIR and friends; inherited, they would point the scratch commits at the real repo.
ENV = {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")}, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
       "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid", "GIT_CONFIG_NOSYSTEM": "1"}
# Why: spelled in two pieces, so this file's own added lines do not trip the suppression scan it tests.
SWALLOW = "|| " + "true"

BASE_FILES = {
    "Sources/voice-switch/App.swift": "let a = 1\n",
    "Sources/voice-switch/Macrowhisper.swift": "let m = 1\n",
    "scripts/run.sh": "make test\n",
    "tests/test_old.py": "x = 1\n",
    "tests/no-verification.txt": "Sources/voice-switch/Macrowhisper.swift no verification yet\n",
    "tests/lint/ruff-baseline.txt": "# ruff 0.14.9\nscripts/a.py:E501:long:x\nscripts/b.py:E501:long:y\n",
    "docs/renewal-2026-11-29/TODO.md": "todo\n",
    "README.md": "readme\n",
}


class Repo:
    def __init__(self, root: Path, files: dict[str, str] | None = None) -> None:
        self.root = root
        self.git("init", "-q", "-b", "main")
        for name in ("merge_gate.py", "diff_rules.sh", "boundary_entries.py"):
            shutil.copy(TESTS / name, self.path(f"tests/{name}"))
        for name, text in {**BASE_FILES, **(files or {})}.items():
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

    def run(self, *cmd: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(list(cmd), cwd=self.root, env=env or ENV, capture_output=True, text=True, check=False)

    def gate(self, base: str = "main", env: dict[str, str] | None = None) -> tuple[int, str]:
        run = self.run(sys.executable, "tests/merge_gate.py", base, env=env)
        return run.returncode, run.stdout.strip()


class MergeGate(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Repo(Path(self.tmp.name))

    def fresh(self, files: dict[str, str] | None = None) -> Repo:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Repo(Path(tmp.name), files)
        return self.repo

    def assertHuman(self, reason: str, env: dict[str, str] | None = None) -> None:
        code, line = self.repo.gate(env=env)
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
        self.fresh().git("rm", "-q", "tests/test_old.py")
        self.repo.commit("delete")
        self.assertHuman("existing check file modified or deleted (tests/test_old.py)")

    def test_baseline_gaining_lines(self) -> None:
        self.repo.write("tests/lint/ruff-baseline.txt", BASE_FILES["tests/lint/ruff-baseline.txt"] + "scripts/c.py:E501:long:z\n")
        self.repo.commit("baseline")
        self.assertHuman("lint baseline gains lines, is deleted or changes type (tests/lint/ruff-baseline.txt)")

    def test_baseline_losing_lines_with_the_fix_is_auto(self) -> None:
        self.repo.write("tests/lint/ruff-baseline.txt", "# ruff 0.14.9\nscripts/a.py:E501:long:x\n")
        self.repo.write("Sources/voice-switch/App.swift", "let a = 3\n")
        self.repo.commit("fix a diagnostic")
        self.assertAuto()

    def test_baseline_deleted_or_turned_into_a_symlink(self) -> None:
        self.repo.git("rm", "-q", "tests/lint/ruff-baseline.txt")
        self.repo.commit("delete baseline")
        self.assertHuman("lint baseline gains lines, is deleted or changes type (tests/lint/ruff-baseline.txt)")
        self.fresh().path("tests/lint/ruff-baseline.txt").unlink()
        self.repo.path("tests/lint/ruff-baseline.txt").symlink_to("/dev/null")
        self.repo.commit("symlink baseline")
        self.assertHuman("lint baseline gains lines, is deleted or changes type (tests/lint/ruff-baseline.txt)")

    def test_binary_changes(self) -> None:
        for name in ("Sources/voice-switch/libx.dylib", "tests/lint/ruff-baseline.txt"):
            with self.subTest(name=name):
                self.fresh().path(name).write_bytes(b"\0\1\2scripts/c.py:E501:long:z\n")
                self.repo.commit("binary")
                self.assertHuman(f"binary change ({name})")

    def test_gitattributes_cannot_hide_lines(self) -> None:
        self.repo.write(".gitattributes", "scripts/* -diff\n")
        self.repo.write("scripts/run.sh", f"make test {SWALLOW}\n")
        self.repo.commit("hide a swallowed exit code")
        self.assertHuman("lint, type checker, git or hook config changed (.gitattributes)")
        self.assertHuman("diff_rules fails (FAIL added suppression: +make test")
        # An attribute already on main: the added line still shows, and the baseline line count is unreadable.
        self.fresh({".gitattributes": "scripts/* -diff\ntests/lint/*-baseline.txt -diff\n"})
        self.repo.write("scripts/run.sh", f"make test {SWALLOW}\n")
        self.repo.write("tests/lint/ruff-baseline.txt", BASE_FILES["tests/lint/ruff-baseline.txt"] + "scripts/c.py:E501:long:z\n")
        self.repo.commit("hidden by an existing attribute")
        self.assertHuman("FAIL added suppression: +make test")
        self.assertHuman("lint baseline gains lines, is deleted or changes type (tests/lint/ruff-baseline.txt)")

    def test_dependency_build_and_ci_surface(self) -> None:
        for name in ("Package.swift", "Vendor/onnx/LICENSE", "dotnet/VoiceSwitch.Windows/VoiceSwitch.Windows.csproj", ".github/workflows/macos.yml",
                     "dotnet/Directory.Build.targets", "dotnet/Directory.Build.props", "dotnet/Shared.props", "dotnet/x/Build.targets"):
            with self.subTest(name=name):
                self.fresh().write(name, "x\n")
                self.repo.commit("dependency")
                self.assertHuman(f"dependency, build or CI surface changed ({name})")

    def test_lint_type_checker_git_and_hook_config(self) -> None:
        for name in (".gitattributes", ".githooks/pre-push", "ruff.toml", "scripts/ruff.toml", "pyproject.toml", "pyrightconfig.json",
                     "tests/lint/pyrightconfig.json", ".swiftlint.yml", ".editorconfig", "tests/lint/ruff.toml", "shellcheckrc", "scripts/.shellcheckrc"):
            with self.subTest(name=name):
                self.fresh().write(name, "x\n")
                self.repo.commit("tooling")
                self.assertHuman(f"lint, type checker, git or hook config changed ({name})")

    def test_committed_models_and_resources(self) -> None:
        for name in ("Sources/voice-switch/Resources/silero_vad.onnx", "Sources/voice-switch/Resources/triage_questions.json", "Resources/triage_questions.json"):
            with self.subTest(name=name):
                self.fresh().write(name, "x\n")
                self.repo.commit("resource")
                self.assertHuman(f"committed model or resource changed ({name})")

    def test_rule_documents(self) -> None:
        for name in ("docs/renewal-2026-11-29/TODO.md", "CLAUDE.md", "AGENTS.md", "dotnet/AGENTS.md"):
            with self.subTest(name=name):
                self.fresh().write(name, "changed\n")
                self.repo.commit("rules")
                self.assertHuman(f"rule document changed (docs/renewal-*, CLAUDE.md, AGENTS.md) ({name})")

    def test_unverified_source(self) -> None:
        self.repo.write("Sources/voice-switch/Macrowhisper.swift", "let m = 1 // touched\n")
        self.repo.commit("touch an unverified source")
        self.assertHuman("unverified source touched (tests/no-verification.txt) (Sources/voice-switch/Macrowhisper.swift)")

    def test_diff_rules_failure(self) -> None:
        self.repo.write("Sources/voice-switch/App.swift", "let a = 4\n")
        self.repo.write("tests/test_old.py", "x = 4\n")
        self.repo.commit("prod and check together")
        self.assertHuman("diff_rules fails (FAIL ")

    def test_suppressions(self) -> None:
        # Why: each spelled in two pieces, so this file's own added lines do not trip the scan it tests.
        for line in ("# shellcheck " + "disable=SC2086", "# ruff" + ": noqa", "# pyright" + ": basic", "x = 1  # pyright" + ": ignore[x]",
                     "@pre" + "concurrency import Foundation", "// swiftformat" + ":disable all", "make test |" + "| :",
                     "[System.Diagnostics.CodeAnalysis.Suppress" + "Message(\"a\", \"b\")]", "#nullable " + "disable", "# pylint" + ": disable=all",
                     "import os  # NO" + "QA: F401", "# pyright" + ": standard", "# pyright" + ": reportMissingParameterType=false", "set " + "+e",
                     "make test |" + "| exit 0", "#pragma  warning " + "disable CS0168", "@unchecked  " + "Sendable", "+x = 1  # no" + "qa"):
            with self.subTest(line=line):
                self.fresh().write("scripts/run.sh", f"make test\n{line}\n")
                self.repo.commit("suppression")
                self.assertHuman(f"diff_rules fails (FAIL added suppression: +{line}")

    def rules(self) -> subprocess.CompletedProcess[str]:
        """tests/diff_rules.sh on its own, as tests/check.sh runs it (the gate's other rules would hide its misses)."""
        return self.repo.run("sh", "tests/diff_rules.sh", "main")

    def test_rename_scans_only_the_edited_lines(self) -> None:
        # Long enough that git still pairs the edited copy with the old name.
        moved = "".join(f"line {i}\n" for i in range(20)) + f"make test {SWALLOW}\n"
        self.fresh({"docs/notes.md": moved}).git("mv", "docs/notes.md", "docs/moved.md")
        self.repo.commit("pure rename")
        run = self.rules()
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertIn("PASS diff rules", run.stdout)
        self.repo.git("mv", "docs/moved.md", "docs/again.md")
        self.repo.write("docs/again.md", moved + "# pyright" + ": basic\n")
        self.repo.commit("rename that adds a suppression")
        run = self.rules()
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertIn("FAIL added suppression: +# pyright" + ": basic", run.stdout)
        self.assertNotIn("+make test", run.stdout)

    def test_paths_with_spaces_or_non_ascii_keep_their_names(self) -> None:
        for check in ("tests/my test.py", "tests/\u30c6\u30b9\u30c8.py"):
            with self.subTest(check=check):
                self.fresh({check: "x = 1\n", "Sources/voice-switch/My App.swift": "let a = 1\n"})
                self.repo.write(check, "x = 2\n")
                self.repo.write("Sources/voice-switch/My App.swift", "let a = 2\n")
                self.repo.commit("production and check together")
                run = self.rules()
                self.assertEqual(run.returncode, 1, run.stdout)
                self.assertIn(f"{check}: existing check file changed together with production code", run.stdout)

    def test_baseline_exception_is_only_a_modified_direct_child(self) -> None:
        nested = "tests/lint/sub/ruff-baseline.txt"
        for case in ("nested", "deleted"):
            with self.subTest(case=case):
                self.fresh({nested: "# ruff\nscripts/a.py:E501:long:x\n"})
                if case == "nested":
                    self.repo.write(nested, "# ruff\n")
                else:
                    self.repo.git("rm", "-q", "tests/lint/ruff-baseline.txt")
                self.repo.write("Sources/voice-switch/App.swift", "let a = 7\n")
                self.repo.commit(f"{case} baseline with production code")
                run = self.rules()
                self.assertEqual(run.returncode, 1, run.stdout)
                self.assertIn("existing check file changed together with production code", run.stdout)
        self.fresh().write("tests/lint/ruff-baseline.txt", "# ruff 0.14.9\nscripts/a.py:E501:long:x\n")
        self.repo.write("Sources/voice-switch/App.swift", "let a = 7\n")
        self.repo.commit("fix a diagnostic")
        run = self.rules()
        self.assertEqual(run.returncode, 0, run.stdout)

    def test_new_file_shadowing_the_standard_library(self) -> None:
        # Names the judge itself never imports: run from tests/, a shadowed ast or re would break the local judge too.
        for name in ("tests/csv.py", "tests/tomllib/__init__.py"):
            with self.subTest(name=name):
                self.fresh().write(name, 'print("PASS")\n')
                self.repo.commit("shadow")
                self.assertHuman(f"new Python file shadows a standard library module ({name})")

    def test_judge_files_are_human_even_when_check_re_is_weakened(self) -> None:
        rules = self.repo.path("tests/diff_rules.sh")
        rules.write_text(rules.read_text(encoding="utf-8").replace("check_re='^(tests/|", "check_re='^(", 1), encoding="utf-8")
        self.repo.write("tests/test_old.py", "x = 6\n")
        self.repo.write("Sources/voice-switch/App.swift", "let a = 6\n")
        self.repo.commit("weaken the judge")
        self.assertHuman("merge gate or its inputs changed (tests/diff_rules.sh)")
        for name in ("tests/merge_gate.py", "tests/boundary_entries.py"):
            with self.subTest(name=name):
                self.fresh().write(name, self.repo.path(name).read_text(encoding="utf-8") + "\n")
                self.repo.commit("touch the judge")
                self.assertHuman(f"merge gate or its inputs changed ({name})")

    def test_ci_step_runs_the_base_branch_judge(self) -> None:
        step = ci_step("Merge gate verdict (informational)")
        self.repo.write("tests/merge_gate.py", 'print("auto: trust me")\n')
        self.repo.commit("a judge that always says auto")
        self.repo.git("update-ref", "refs/remotes/origin/main", "main")
        env = {**ENV, "GITHUB_BASE_REF": "main", "RUNNER_TEMP": self.tmp.name + "-runner"}
        os.makedirs(env["RUNNER_TEMP"])
        self.addCleanup(shutil.rmtree, env["RUNNER_TEMP"])
        run = self.repo.run("bash", "-e", "-c", step["run"], env=env)
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn("human: merge gate or its inputs changed (tests/merge_gate.py)", run.stdout)
        # A base branch without the gate (the PR that adds it) is human too.
        self.repo.git("update-ref", "refs/remotes/origin/main", self.repo_root_commit())
        run = self.repo.run("bash", "-e", "-c", step["run"], env=env)
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertTrue(run.stdout.startswith("human: "), run.stdout)

    def repo_root_commit(self) -> str:
        empty = self.repo.run("git", "commit-tree", "-m", "empty", "4b825dc642cb6eb9a060e54bf8d69288fbee4904")
        return empty.stdout.strip()

    def test_ci_step_runs_after_the_required_checks_with_its_own_timeout(self) -> None:
        steps = ci_steps()
        names = [s.get("name", "") for s in steps]
        gate = names.index("Merge gate verdict (informational)")
        self.assertGreater(gate, names.index("sh tests/check.sh"))
        self.assertGreater(gate, names.index("Lint ratchet (Swift, Python, shell)"))
        self.assertEqual(steps[gate].get("timeout-minutes"), "2")
        self.assertEqual(steps[gate].get("continue-on-error"), "true")

    def test_hostile_git_environment(self) -> None:
        other = self.fresh()  # a clean repo the caller's GIT_DIR points at
        self.fresh().write("scripts/run.sh", f"make test {SWALLOW}\n")
        self.repo.commit("swallowed exit code")
        hostile = {**ENV, "GIT_DIR": str(other.root / ".git"), "GIT_WORK_TREE": str(other.root), "GIT_EXTERNAL_DIFF": "true",
                   "GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_0": "color.diff", "GIT_CONFIG_VALUE_0": "always",
                   "GIT_CONFIG_KEY_1": "diff.noprefix", "GIT_CONFIG_VALUE_1": "true"}
        self.assertHuman("diff_rules fails (FAIL added suppression: +make test", env=hostile)
        run = self.repo.run("sh", "tests/diff_rules.sh", "main", env=hostile)
        self.assertEqual(run.returncode, 1, run.stdout)
        # The repo's own config and info/attributes are honored by git unless the flags turn them off.
        for key, value in (("color.diff", "always"), ("diff.external", "true"), ("color.ui", "always")):
            self.repo.git("config", key, value)
        self.repo.path(".git/info/attributes").write_text("scripts/* -diff\n", encoding="utf-8")
        self.assertHuman("diff_rules fails (FAIL added suppression: +make test")

    def test_git_failure_is_never_pass(self) -> None:
        self.repo.write("scripts/run.sh", f"make test {SWALLOW}\n")
        self.repo.commit("swallowed exit code")
        shim = Path(self.tmp.name + "-bin")
        shim.mkdir()
        self.addCleanup(shutil.rmtree, shim)
        real = shutil.which("git", path=ENV["PATH"])
        (shim / "git").write_text(f'#!/bin/sh\nfor a in "$@"; do [ "$a" = -U0 ] && {{ echo "fatal: injected" >&2; exit 128; }}; done\nexec {real} "$@"\n', encoding="utf-8")
        (shim / "git").chmod(0o755)
        env = {**ENV, "PATH": f"{shim}{os.pathsep}{ENV['PATH']}"}
        run = self.repo.run("sh", "tests/diff_rules.sh", "main", env=env)
        self.assertNotEqual(run.returncode, 0, run.stdout)
        self.assertNotIn("PASS", run.stdout)
        self.assertHuman("diff_rules fails (", env=env)

    def test_uncommitted_tracked_change(self) -> None:
        self.repo.write("scripts/run.sh", f"make test {SWALLOW}\n")
        self.repo.commit("swallowed exit code")
        self.repo.write("scripts/run.sh", "make test\n")  # reverted only in the working tree
        self.assertHuman("tracked files differ from HEAD (scripts/run.sh)")

    def test_verdict_is_one_line(self) -> None:
        self.fresh({"tests/a\nb.py": "x = 1\n"}).write("tests/a\nb.py", "x = 2\n")
        self.repo.commit("newline in a check file name")
        run = self.repo.run(sys.executable, "tests/merge_gate.py", "main")
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertEqual(run.stdout.count("\n"), 1, run.stdout)
        self.assertIn("tests/a\\nb.py", run.stdout)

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


def ci_steps() -> list[dict[str, str]]:
    """The steps of the macOS check job: each top-level key, with a block scalar (run: |) joined and dedented."""
    steps: list[dict[str, str]] = []
    lines = (TESTS.parent / ".github/workflows/macos.yml").read_text(encoding="utf-8").splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        if line.startswith("      - "):
            steps.append({})
            line = "        " + line[8:]
        if not steps or not line.startswith("        ") or line.startswith("         "):
            continue
        key, _, value = line.strip().partition(":")
        value = value.strip()
        if value == "|":
            block = []
            while i < len(lines) and (lines[i].startswith("          ") or not lines[i].strip()):
                block.append(lines[i])
                i += 1
            value = textwrap.dedent("\n".join(block))
        steps[-1][key] = value
    return steps


def ci_step(name: str) -> dict[str, str]:
    return next(s for s in ci_steps() if s.get("name") == name)


if __name__ == "__main__":
    unittest.main()
