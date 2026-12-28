""".githooks/commit-msg, run by a real git commit: a subject that says nothing is refused, a short one that names its target is not."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
# The first two are on main: 16af2a4 (#218) and an older base update.
REFUSED = ["update", "Update (base update)", "fix", "misc", "WIP", "wip.", "fix: update", "chore(hooks): fix", "fix:", "x", "...", "更新", "修正。",
           "\n# comment\nupdate\n\nbody"]
# Real subjects from main, then git's own.
ACCEPTED = ["chore/mise dotnet java (#178)", "style: apply swift format", "文中の未登録の宛先と、製品の話に見える依頼も確認に回す",
            "fix(config): 範囲外の時間設定で落ちないよう 0〜1 日に丸める", "update README", "誤字を直す", "Merge branch 'main' into fix/x",
            'Revert "update"', "fixup! fix: 停止語"]


class CommitMsg(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        # Only this hook: the pre-commit lint builds Swift. copy keeps the mode, so a lost exec bit fails here too.
        hooks = Path(tmp.name) / "hooks"
        hooks.mkdir()
        shutil.copy(ROOT / ".githooks/commit-msg", hooks)
        # Why: inside a git hook GIT_DIR points at this repository, and the commits below would land in it.
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.git = ["git", "-C", tmp.name, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", f"core.hooksPath={hooks}"]
        self.run_git("init", "-q")

    def run_git(self, *args, **kwargs):
        return subprocess.run([*self.git, *args], env=self.env, capture_output=True, text=True, **kwargs)

    def commit(self, message):
        return self.run_git("commit", "-q", "--allow-empty", "--cleanup=strip", "-F", "-", input=message)

    def test_refuses_a_subject_that_says_nothing(self):
        for message in REFUSED:
            with self.subTest(message=message):
                done = self.commit(message)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn("Write what changed and why", done.stderr)
        self.assertNotEqual(self.run_git("rev-parse", "--verify", "-q", "HEAD").returncode, 0, "a refused commit was created")

    def test_accepts_a_subject_that_names_its_target(self):
        for message in ACCEPTED:
            with self.subTest(message=message):
                done = self.commit(message)
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual(self.run_git("log", "-1", "--format=%s").stdout.strip(), message)


if __name__ == "__main__":
    unittest.main()
