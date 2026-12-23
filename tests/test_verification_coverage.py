"""covers.txt entries must name a declaration that is still in their file."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "verification_coverage.py"
SWIFT = "Sources/voice-switch/New.swift"
CS = "dotnet/App/Tray.cs"
FILES = {
    "Sources/voice-switch/Old.swift": "struct Kept {}\n",
    SWIFT: "public enum Moved: String {\n    case a\n}\n",
    CS: "public sealed class Tray\n{\n    public static (int State, string? Error)? RunEnded(\n        int state) => null;\n}\n",
    "tests/no-verification.txt": "",
    ".claude/skills/verify-thing/SKILL.md": "",
}


def gate(covers):
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in {**FILES, ".claude/skills/verify-thing/covers.txt": covers}.items():
            path = Path(tmp, name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        subprocess.run(["git", "init", "-q", tmp], check=True)
        subprocess.run(["git", "-C", tmp, "add", "."], check=True)
        return subprocess.run([sys.executable, str(SCRIPT), "gate"], cwd=tmp, capture_output=True, text=True)


class CoversNameCurrentDeclarations(unittest.TestCase):
    def test_current_names_pass_with_a_tuple_return_type(self):
        done = gate(f"Sources/voice-switch/Old.swift Kept\n{SWIFT} Moved\n{CS} Tray.RunEnded\n")
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_a_moved_declaration_fails_and_names_its_new_file(self):
        done = gate(f"Sources/voice-switch/Old.swift Moved\n{SWIFT}\n{CS}\n")
        self.assertEqual(done.returncode, 1, done.stdout)
        self.assertIn(f"names Moved, which Sources/voice-switch/Old.swift does not declare; it is declared in {SWIFT}",
                      done.stderr)


if __name__ == "__main__":
    unittest.main()
