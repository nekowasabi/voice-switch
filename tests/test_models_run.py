"""Every TLA+ model is run by tests/check.sh: Boundary.tla was run by nothing and stayed on the pre-#99 order until 2026-12-10."""
import importlib.util
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def unrun_models(models: list[str], check_sh: str) -> list[str]:
    lines = [line for line in check_sh.splitlines() if re.match(r"\s*(model|step) ", line)]
    return [m for m in models if not any(f"{Path(m).parent}/" in line for line in lines)]


def missing_configs(root: Path, models: list[str]) -> list[str]:
    spec = importlib.util.spec_from_file_location("voice_control_check", root / "tests/voice-control/check.py")
    assert spec and spec.loader
    check = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(check)
    paths = [Path(m) for m in models if m.startswith(".claude/skills/")]
    configs = [p.with_name(f"{name}.cfg") for p in paths for name in check.CONFIGS.get(p.stem, {p.stem: None})]
    return [str(c) for c in configs if not (root / c).exists()]


class ModelsRun(unittest.TestCase):
    def test_every_model_has_the_configs_check_py_opens(self) -> None:
        models = subprocess.run(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "*.tla"],
            cwd=ROOT, capture_output=True, text=True, check=True,
        ).stdout.split()
        self.assertEqual(missing_configs(ROOT, models), [], "name the model's .cfg files in CONFIGS in tests/voice-control/check.py")

    def test_every_model_is_run(self) -> None:
        models = subprocess.run(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "*.tla"],
            cwd=ROOT, capture_output=True, text=True, check=True,
        ).stdout.split()
        self.assertTrue(models)
        unrun = unrun_models(models, (ROOT / "tests/check.sh").read_text(encoding="utf-8"))
        self.assertEqual(unrun, [], "add a model line to tests/check.sh that runs a script in each model's folder")

    def test_a_comment_does_not_count_as_a_run(self) -> None:
        self.assertEqual(unrun_models(["a/b/M.tla"], '# model "m" sh a/b/check.sh\n'), ["a/b/M.tla"])
        self.assertEqual(unrun_models(["a/b/M.tla"], 'model "m" sh a/b/check.sh\n'), [])


if __name__ == "__main__":
    unittest.main()
