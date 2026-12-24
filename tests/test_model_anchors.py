"""A TLA+ model rests on a few lines of code (anchors.tsv beside it, in its skill or tests/voice-control: name<TAB>text). When one changes, the model may
describe code that no longer exists and still pass, so this fails until the model and the anchor are updated together.
order.tsv beside it (before<TAB>after, anchor names in the same file) fails when two separately anchored steps swap."""

from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).parents[1]


def squeeze(text):
    return " ".join(text.split())


def stale_anchors(root):
    stale = []
    # Why tests/voice-control too: DictationOutput.tla stayed on old code twice with no check failing (73adba5, b91c3a9).
    for table in sorted(root.glob(".claude/skills/verify-*/anchors.tsv")) + sorted(root.glob("tests/voice-control/anchors.tsv")):
        covers = [line.split()[0] for line in table.with_name("covers.txt").read_text(encoding="utf-8").splitlines() if line.strip()]
        code = "\0".join(squeeze((root / path).read_text(encoding="utf-8")) for path in sorted(set(covers)))
        at = {}
        for line in table.read_text(encoding="utf-8").splitlines():
            name, text = line.split("\t", 1)
            found = code.count(squeeze(text))
            if found != 1:
                stale.append(f"{table.relative_to(root)}: {name} found {found} times: {text}")
            at[name] = code.find(squeeze(text))
        order = table.with_name("order.tsv")
        for line in order.read_text(encoding="utf-8").splitlines() if order.exists() else []:
            first, then = line.split("\t")
            if not 0 <= at[first] < at[then]:
                stale.append(f"{order.relative_to(root)}: {first} must come before {then}")
    return stale


def git(root, *args):
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, check=False)


def unread_models(root, base):
    """Tables whose old anchor text changed since base while the model and the skill's map beside them did not."""
    unread = []
    for path in git(root, "diff", "--name-only", base, "--", "*anchors.tsv").stdout.splitlines():
        old = git(root, "show", f"{base}:{path}")
        table = root / path
        if old.returncode or not table.exists() or set(old.stdout.splitlines()) <= set(table.read_text(encoding="utf-8").splitlines()):
            continue
        folder = Path(path).parent
        if not git(root, "diff", "--name-only", base, "--", f"{folder}/*.tla", f"{folder}/SKILL.md").stdout:
            unread.append(path)
    return unread


# Why: these had no anchors when the rule came (2026-12-25). The set may only shrink.
UNANCHORED = {"verify-autowake-mic-parity", "verify-config-launch", "verify-meet-pause", "verify-meet-pause-windows",
              "verify-triage-call-names", "verify-triage-execution", "verify-voice-switch-mac"}


def unanchored_skills(root):
    """Verify skills that hold a TLA+ model and no anchors.tsv."""
    skills = root / ".claude/skills"
    return {path.relative_to(skills).parts[0] for path in skills.glob("verify-*/**/*.tla")
            if not (skills / path.relative_to(skills).parts[0] / "anchors.tsv").exists()}


class ModelAnchors(unittest.TestCase):
    def test_every_new_model_names_the_code_it_rests_on(self):
        # Why: StopHold.tla came without anchors (e34b338) and never said that the silence end waits for it.
        self.assertEqual(unanchored_skills(ROOT), UNANCHORED,
                         "over: add anchors.tsv (name<TAB>the code line a model step rests on) to the skill; under: drop it from UNANCHORED")

    def test_a_changed_anchor_comes_with_its_model(self):
        # Why: 0d53efe updated an anchor to pass while the model's map still said only the HAL detector hears speech.
        base = git(ROOT, "merge-base", "HEAD", "origin/main").stdout.strip() or git(ROOT, "merge-base", "HEAD", "main").stdout.strip()
        self.assertTrue(base, "no merge-base with main")
        self.assertEqual(unread_models(ROOT, base), [], "re-read the model against the changed code, then update its .tla or the SKILL.md map beside the anchor")

    def test_models_rest_on_the_current_code(self):
        self.assertEqual(stale_anchors(ROOT), [], "update the .tla action this anchor names, then the anchor")

    def test_two_steps_in_another_order_are_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            skill = Path(tmp, ".claude/skills/verify-x")
            skill.mkdir(parents=True)
            (skill / "covers.txt").write_text("a.swift\n")
            (skill / "anchors.tsv").write_text("Order\trebase() reset()\n")
            Path(tmp, "a.swift").write_text("rebase()\n  reset()\n")
            self.assertEqual(stale_anchors(Path(tmp)), [])
            Path(tmp, "a.swift").write_text("reset()\n  rebase()\n")
            self.assertEqual(len(stale_anchors(Path(tmp))), 1)

    def test_two_anchored_steps_swapped_are_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            skill = Path(tmp, ".claude/skills/verify-x")
            skill.mkdir(parents=True)
            (skill / "covers.txt").write_text("a.swift\n")
            (skill / "anchors.tsv").write_text("MuseRecheck\tguard current() else {\nPost\tpostKey(0x09)\n")
            (skill / "order.tsv").write_text("MuseRecheck\tPost\n")
            Path(tmp, "a.swift").write_text("guard current() else {\n}\npostKey(0x09)\n")
            self.assertEqual(stale_anchors(Path(tmp)), [])
            Path(tmp, "a.swift").write_text("postKey(0x09)\nguard current() else {\n}\n")
            self.assertEqual(stale_anchors(Path(tmp)), [".claude/skills/verify-x/order.tsv: MuseRecheck must come before Post"])


if __name__ == "__main__":
    unittest.main()
