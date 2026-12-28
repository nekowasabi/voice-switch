"""A TLA+ model rests on a few lines of code (anchors.tsv beside it, in its skill or tests/voice-control: name<TAB>text). When one changes, the model may
describe code that no longer exists and still pass, so this fails until the model and the anchor are updated together.
order.tsv beside it (before<TAB>after, anchor names in the same file) fails when two separately anchored steps swap."""

from pathlib import Path
import re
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
UNANCHORED = {"verify-autowake-mic-parity", "verify-config-launch", "verify-meet-pause-windows",
              "verify-triage-call-names", "verify-triage-execution", "verify-voice-switch-mac"}


def unanchored_skills(root):
    """Verify skills that hold a TLA+ model and no anchors.tsv."""
    skills = root / ".claude/skills"
    return {path.relative_to(skills).parts[0] for path in skills.glob("verify-*/**/*.tla")
            if not (skills / path.relative_to(skills).parts[0] / "anchors.tsv").exists()}


# Names in the skills' text that belong to Win32 or Superwhisper, not to this repository.
FOREIGN = {"SendInput", "SetCursorPos", "recordingDevice", "systemAudioEnabled", "voiceModelID"}


def dead_names(docs, code):
    """camelCase names in backticks in docs ({path: text}) that code holds nowhere. A name that only moved, or one without a hump, is not caught."""
    known = {word.lower() for word in re.findall(r"\w+", code)} | {name.lower() for name in FOREIGN}
    dead = []
    for path, text in docs.items():
        for number, line in enumerate(text.splitlines(), 1):
            for span in re.findall(r"`([A-Za-z_][\w.]*)(?:\([^`)]*\))?`", line):
                dead += [f"{path}:{number}: {word}" for word in span.split(".") if re.search("[a-z][A-Z]", word) and word.lower() not in known]
    return dead


def skill_docs_and_code(root):
    docs, code = {}, []
    for path in git(root, "ls-files", "-z", "-c", "-o", "--exclude-standard").stdout.split("\0"):
        file = root / path
        # Why not this file: the names it lists would count as code.
        if not path or not file.is_file() or file == Path(__file__).resolve():
            continue
        if path.endswith(".md"):
            if path.startswith((".claude/skills/", ".cursor/skills/")):
                docs[path] = file.read_text(encoding="utf-8")
        else:
            code.append(file.read_bytes().decode("utf-8", "ignore"))
    return docs, "\n".join(code)


class ModelAnchors(unittest.TestCase):
    def test_skills_name_only_code_that_exists(self):
        # Why: the skills told a reader to check LoopbackShadow for seven weeks after bae616b deleted it.
        docs, code = skill_docs_and_code(ROOT)
        self.assertTrue(docs and code)
        self.assertEqual(dead_names(docs, code), [], "name what the code has now, or add a Win32 or Superwhisper name to FOREIGN")

    def test_a_deleted_name_is_dead(self):
        docs = {"a.md": "`Loop.startNow(x)` and\n`loopbackDb`, `PasswordEnv`, `SendInput`, `plain`, `a longName here`"}
        self.assertEqual(dead_names(docs, "class Loop { passwordEnv }"), ["a.md:1: startNow", "a.md:2: loopbackDb"])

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
