"""A TLA+ model rests on a few lines of code (anchors.tsv in its skill: name<TAB>text). When one changes, the model may
describe code that no longer exists and still pass, so this fails until the model and the anchor are updated together."""

from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).parents[1]


def squeeze(text):
    return " ".join(text.split())


def stale_anchors(root):
    stale = []
    for table in sorted(root.glob(".claude/skills/verify-*/anchors.tsv")):
        covers = [line.split()[0] for line in table.with_name("covers.txt").read_text(encoding="utf-8").splitlines() if line.strip()]
        code = "\0".join(squeeze((root / path).read_text(encoding="utf-8")) for path in sorted(set(covers)))
        for line in table.read_text(encoding="utf-8").splitlines():
            name, text = line.split("\t", 1)
            found = code.count(squeeze(text))
            if found != 1:
                stale.append(f"{table.relative_to(root)}: {name} found {found} times: {text}")
    return stale


class ModelAnchors(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()
