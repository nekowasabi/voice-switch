"""The boundary list check, driven as a CLI on a small made-up tree: each mutant a reviewer reproduced fails."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "boundary_list.py"
T = chr(96)
OWN = "4242"  # stands for this PR's own number, as CI passes it


def row(n, entry="src/entry.py:parse", guard=f"{T}tests/alpha.sh{T}", manual="なし"):
    return f"| {n} | 例 | {T}{entry}{T} | {guard} | {manual} |"


DOC = "\n".join([
    "# 一覧",
    "",
    "| # | 境界 | 型にする入口 | 守る検査 | 手で走らせる検査 |",
    "|---|---|---|---|---|",
    row(1),
    row(2, guard=f"{T}tests/test_beta.py{T}"),
    row(3, guard=f"{T}.claude/skills/verify-thing{T}（CHECK_FULL）"),
    row(4, guard=f"{T}dotnet/VoiceSwitch.Windows.Tests/FooTests.cs{T}"),
    row(5, entry="src/Thing.cs:Owner.Read", guard=f"{T}tests/gamma.sh{T}、{T}tests/alpha.sh{T}"),
    row(6, manual=f"{T}tests/manual.sh{T}"),
    row(7),
    row(8),
    "",
    "## 既知の問題",
    "",
    f"- 済み（#{OWN}）: 直った。",
    "- 未解決（残り）: まだ。",
    "",
])
CHECK_SH = "\n".join([
    "#!/bin/sh",
    "# step \"commented\" sh tests/manual.sh",
    "step \"alpha\" sh tests/alpha.sh",
    "step \"python tests\" python3 -m unittest discover -s tests -p 'test_*.py'",
    "model \"thing\" sh .claude/skills/verify-thing/check.sh design",
    "",
])
WORKFLOW = "\n".join([
    "name: ci",
    "on:",
    "  pull_request:",
    "jobs:",
    "  w:",
    "    runs-on: x",
    "    steps:",
    "      - name: build",
    "        run: dotnet build dotnet/VoiceSwitch.Windows.Tests/VoiceSwitch.Windows.Tests.csproj",
    "      - name: tests",
    "        run: dotnet run --project dotnet/VoiceSwitch.Windows.Tests/VoiceSwitch.Windows.Tests.csproj",
    "      - name: gamma",
    "        run: |",
    "          echo start",
    "          sh tests/gamma.sh",
    "",
])
PROGRAM = "\n".join([
    "var tests = new (string Name, Func<int> Test)[]",
    "{",
    "    (\"foo runs\", () => FooTests.Run()),",
    "};",
    "",
])
FILES = {
    "docs/renewal-2026-11-29/boundaries.md": DOC,
    "tests/check.sh": CHECK_SH,
    ".github/workflows/ci.yml": WORKFLOW,
    "dotnet/VoiceSwitch.Windows.Tests/Program.cs": PROGRAM,
    "dotnet/VoiceSwitch.Windows.Tests/VoiceSwitch.Windows.Tests.csproj": "<Project />\n",
    "dotnet/VoiceSwitch.Windows.Tests/FooTests.cs": "internal static class FooTests { public static int Run() { return 0; } }\n",
    "src/entry.py": "def parse():\n    return 0\n",
    "src/Thing.cs": "public static class Owner\n{\n    public static int Read(string s) { return 0; }\n}\npublic static class Other\n{\n}\n",
    "tests/alpha.sh": "",
    "tests/gamma.sh": "",
    "tests/manual.sh": "",
    "tests/test_beta.py": "",
    ".claude/skills/verify-thing/check.sh": "",
}


def run(*mutations, own=OWN, ci="true", subjects=()):
    """Exit code and stderr of the CLI on the made-up tree after each (file, old, new) replacement.

    When the history matters (subjects, or own is not the doc's #OWN), the tree is a git repository with one commit,
    then an empty commit per subject.
    """
    files = dict(FILES)
    for name, old, new in mutations:
        assert files[name].count(old) == 1, (name, old)
        files[name] = files[name].replace(old, new)
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in files.items():
            (Path(tmp) / name).parent.mkdir(parents=True, exist_ok=True)
            (Path(tmp) / name).write_text(text, encoding="utf-8")
        if subjects or own != OWN:  # only these reach the git history; the rest skip the slower init
            git = ["git", "-C", tmp, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
            subprocess.run([*git, "init", "-q"], check=True)
            subprocess.run([*git, "add", "-A"], check=True)
            for subject in ("init", *subjects):
                subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", subject], check=True)
        env = {k: v for k, v in os.environ.items() if k != "BOUNDARY_LIST_PR"}
        env["BOUNDARY_LIST_PR"] = own
        env["CI"] = ci
        done = subprocess.run([sys.executable, str(SCRIPT), "--root", tmp], capture_output=True, text=True, env=env, check=False)
    return done.returncode, done.stdout + done.stderr


DOC_FILE, CHECK, CI, RUNNER = "docs/renewal-2026-11-29/boundaries.md", "tests/check.sh", ".github/workflows/ci.yml", "dotnet/VoiceSwitch.Windows.Tests/Program.cs"


class Fixture(unittest.TestCase):
    def test_passes(self):
        code, out = run()
        self.assertEqual(code, 0, out)
        self.assertIn("PASS boundary list", out)


class NotRun(unittest.TestCase):
    """A guard fails once nothing runs it, whatever text still names it."""

    def assertNotRun(self, path, *mutations):
        code, out = run(*mutations)
        self.assertEqual(code, 1, out)
        self.assertIn(f"(b) check {path} is not run", out)

    def test_echo(self):
        self.assertNotRun("tests/alpha.sh", (CHECK, "step \"alpha\" sh tests/alpha.sh", "step \"alpha\" echo tests/alpha.sh"))

    def test_after_false(self):
        self.assertNotRun("tests/alpha.sh", (CHECK, "step \"alpha\" sh", "false && step \"alpha\" sh"))
        self.assertNotRun("tests/gamma.sh", (CI, "          sh tests/gamma.sh", "          false && sh tests/gamma.sh"))

    def test_options_that_do_not_run_the_script(self):
        self.assertNotRun("tests/alpha.sh", (CHECK, "step \"alpha\" sh tests/alpha.sh", "step \"alpha\" sh -n tests/alpha.sh"))
        self.assertNotRun("tests/gamma.sh", (CI, "          sh tests/gamma.sh", "          python3 -I -m py_compile tests/gamma.sh"))

    def test_ci_line_after_exit_or_before_true(self):
        self.assertNotRun("tests/gamma.sh", (CI, "          echo start", "          exit 0"))
        self.assertNotRun("tests/gamma.sh", (CI, "          echo start", "          return"))
        for tail in (" " + "|" + "| true", "; true"):
            self.assertNotRun("tests/gamma.sh", (CI, "          sh tests/gamma.sh", "          sh tests/gamma.sh" + tail))

    def test_removed_step(self):
        self.assertNotRun("tests/alpha.sh", (CHECK, "step \"alpha\" sh tests/alpha.sh\n", ""))

    def test_commented_ci_line(self):
        self.assertNotRun("tests/gamma.sh", (CI, "          sh tests/gamma.sh", "          # sh tests/gamma.sh"))

    def test_ci_step_that_may_fail_or_skip(self):
        for key in ("continue-on-error: true", "if: failure()", "if: false"):
            self.assertNotRun("tests/gamma.sh", (CI, "      - name: gamma\n", f"      - name: gamma\n        {key}\n"))

    def test_ci_job_that_may_fail_or_skip(self):
        for key in ("continue-on-error: true", "if: false"):
            # written after steps:, so the job's earlier steps must be dropped too
            self.assertNotRun("dotnet/VoiceSwitch.Windows.Tests/FooTests.cs", (CI, "          sh tests/gamma.sh\n", f"          sh tests/gamma.sh\n    {key}\n"))

    def test_workflow_not_on_pull_requests(self):
        self.assertNotRun("tests/gamma.sh", (CI, "  pull_request:", "  workflow_dispatch:"))

    def test_trigger_commented_out_or_unread(self):
        self.assertNotRun("tests/gamma.sh", (CI, "  pull_request:", "  push:\n  # pull_request:"))
        self.assertNotRun("tests/gamma.sh", (CI, "on:\n  pull_request:", "on: {pull_request: {}}"))  # a form not read fails closed

    def test_trigger_inline_forms(self):
        for form in ("on: [push, pull_request]", "on: pull_request", "on:\n  push:\n    branches: [main]\n  pull_request:\n  workflow_dispatch:"):
            code, out = run((CI, "on:\n  pull_request:", form))
            self.assertEqual(code, 0, (form, out))

    def test_build_only(self):
        self.assertNotRun("dotnet/VoiceSwitch.Windows.Tests/FooTests.cs", (CI, "run: dotnet run --project", "run: dotnet build"))

    def test_runner_registration_removed(self):
        self.assertNotRun("dotnet/VoiceSwitch.Windows.Tests/FooTests.cs", (RUNNER, "() => FooTests.Run()", "() => 0"))

    def test_runner_names_the_test_without_calling_it(self):
        self.assertNotRun("dotnet/VoiceSwitch.Windows.Tests/FooTests.cs", (RUNNER, "() => FooTests.Run()", "() => nameof(FooTests.Run).Length"))

    def test_runner_method_group(self):
        code, out = run((RUNNER, "() => FooTests.Run()", "FooTests.Run"))
        self.assertEqual(code, 0, out)

    def test_discover_step_removed(self):
        code, out = run((CHECK, "step \"python tests\" python3 -m unittest discover -s tests -p 'test_*.py'\n", ""))
        self.assertEqual(code, 1, out)
        self.assertIn("no step runs python3 -m unittest discover", out)
        self.assertIn("(b) check tests/test_beta.py is not run", out)


class CheckFull(unittest.TestCase):
    def test_model_only_needs_the_mark(self):
        code, out = run((DOC_FILE, "（CHECK_FULL）", ""))
        self.assertEqual(code, 1, out)
        self.assertIn("runs only with CHECK_FULL=1", out)

    def test_every_change_check_must_not_carry_it(self):
        code, out = run((DOC_FILE, f"{T}tests/test_beta.py{T}", f"{T}tests/test_beta.py{T}（CHECK_FULL）"))
        self.assertEqual(code, 1, out)
        self.assertIn("runs on every change; drop （CHECK_FULL）", out)


class Shape(unittest.TestCase):
    def assertFails(self, reason, *mutations):
        code, out = run(*mutations)
        self.assertEqual(code, 1, out)
        self.assertIn(reason, out)

    def test_empty_table(self):
        self.assertFails("(f) boundary ids", (DOC_FILE, DOC[DOC.index(row(1)):DOC.index(row(8)) + len(row(8)) + 1], ""))

    def test_blank_line_inside_table(self):
        self.assertFails("(f) table line after the table ended", (DOC_FILE, row(1) + "\n", row(1) + "\n\n"))

    def test_duplicate_id(self):
        self.assertFails("(f) boundary ids", (DOC_FILE, row(8), row(7)))

    def test_column_count(self):
        self.assertFails("(f) 4 cells", (DOC_FILE, row(7), row(7).replace(" | なし |", " |")))

    def test_empty_cell(self):
        self.assertFails("(f) empty cell", (DOC_FILE, row(7), row(7).replace("| 例 |", "|  |")))

    def test_table_github_does_not_show(self):
        header = "| # | 境界 | 型にする入口 | 守る検査 | 手で走らせる検査 |\n"
        self.assertFails("(f) the table is inside an HTML comment", (DOC_FILE, header, "<!--\n" + header), (DOC_FILE, row(8) + "\n", row(8) + "\n-->\n"))
        self.assertFails("(f) the separator row has 1 columns, the header has 5", (DOC_FILE, "|---|---|---|---|---|\n", "|---|\n"))
        self.assertFails("(f) a column name repeats", (DOC_FILE, "| 境界 |", "| 守る検査 |"))

    def test_missing_separator(self):
        self.assertFails("(f) no separator row", (DOC_FILE, "|---|---|---|---|---|\n", ""))

    def test_unticked_path(self):
        self.assertFails("(g) 守る検査 holds text outside", (DOC_FILE, row(7), row(7).replace(f"{T}tests/alpha.sh{T}", f"{T}tests/alpha.sh{T}、tests/nope.sh")))
        self.assertFails("(g) 型にする入口 holds text outside", (DOC_FILE, row(7), row(7).replace(f"{T}src/entry.py:parse{T}", f"{T}src/entry.py:parse{T} ほか")))

    def test_missing_path(self):
        self.assertFails("(a) check tests/gone.sh does not exist", (DOC_FILE, row(7), row(7).replace("alpha", "gone")))

    def test_manual_check_that_runs(self):
        self.assertFails("(e) manual check tests/alpha.sh is run", (DOC_FILE, f"{T}tests/manual.sh{T}", f"{T}tests/alpha.sh{T}"))


class Entries(unittest.TestCase):
    def assertMissing(self, entry):
        code, out = run((DOC_FILE, "src/Thing.cs:Owner.Read", entry))
        self.assertEqual(code, 1, out)
        self.assertIn(f"(c) typed entry {entry} does not exist", out)

    def test_wrong_owner_type(self):
        self.assertMissing("src/Thing.cs:Other.Read")

    def test_no_type(self):
        self.assertMissing("src/Thing.cs:Read")

    def test_missing_function(self):
        code, out = run((DOC_FILE, row(7), row(7, entry="src/entry.py:parsed")))
        self.assertEqual(code, 1, out)
        self.assertIn("(c) typed entry src/entry.py:parsed does not exist", out)


class Issues(unittest.TestCase):
    def test_unknown_pr_number(self):
        code, out = run(own="4243")
        self.assertEqual(code, 1, out)
        self.assertIn(f"(d) #{OWN} is not a merged PR", out)

    def test_unknown_pr_number_is_unverified_outside_ci(self):
        code, out = run(own="4243", ci="")
        self.assertEqual(code, 0, out)
        self.assertIn(f"UNVERIFIED boundaries.md:", out)
        self.assertIn(f"#{OWN} is not a merged PR", out)

    def test_squash_merge_counts_as_merged(self):
        code, out = run(own="4243", subjects=(f"docs: 境界の一覧を照合する (#{OWN})",))
        self.assertEqual(code, 0, out)
        self.assertNotIn("UNVERIFIED", out)

    def test_plain_line_before_the_first_bullet(self):
        code, out = run((DOC_FILE, f"- 済み（#{OWN}）", f"前置き。\n\n- 済み（#{OWN}）"))
        self.assertEqual(code, 1, out)
        self.assertIn("(d) not a top-level - bullet with a status: 前置き", out)

    def test_status_missing(self):
        code, out = run((DOC_FILE, "- 未解決（残り）:", "- まだ:"))
        self.assertEqual(code, 1, out)
        self.assertIn("(d) known issue without", out)

    def test_bullet_that_is_not_top_level(self):
        for bullet in ("  - 未解決（残り）:", "* 未解決（残り）:", "1. 未解決（残り）:"):
            code, out = run((DOC_FILE, "- 未解決（残り）:", bullet))
            self.assertEqual(code, 1, out)
            self.assertIn("(d) not a top-level - bullet", out)


if __name__ == "__main__":
    unittest.main()
