"""A verify skill that names deleted code sends its reader after something that is gone, so this fails until the text names what the code has now."""

from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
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
    for path in subprocess.run(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard"], cwd=root, capture_output=True, text=True, check=True).stdout.split("\0"):
        file = root / path
        # Why not this file: the names it lists would count as code.
        if not path or not file.is_file() or file == Path(__file__).resolve():
            continue
        if path.endswith(".md"):
            if path.startswith((".claude/skills/", ".cursor/skills/")):
                docs[path] = file.read_text(encoding="utf-8")
        else:
            code += [path, file.read_bytes().decode("utf-8", "ignore")]
    return docs, "\n".join(code)


class SkillNames(unittest.TestCase):
    def test_skills_name_only_code_that_exists(self):
        # Why: the skills told a reader to check LoopbackShadow for seven weeks after bae616b deleted it.
        docs, code = skill_docs_and_code(ROOT)
        self.assertTrue(docs and code)
        self.assertEqual(dead_names(docs, code), [], "name what the code has now, or add a Win32 or Superwhisper name to FOREIGN")

    def test_a_deleted_name_is_dead(self):
        docs = {"a.md": "`Loop.startNow(x)` and\n`loopbackDb`, `PasswordEnv`, `SendInput`, `plain`, `a longName here`"}
        self.assertEqual(dead_names(docs, "class Loop { passwordEnv }"), ["a.md:1: startNow", "a.md:2: loopbackDb"])


if __name__ == "__main__":
    unittest.main()
