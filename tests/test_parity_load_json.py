"""run_parity.load_json takes only a top-level JSON object and names the file it rejects."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

RUN_PARITY = Path(__file__).resolve().parent / "parity" / "run_parity.py"
_spec = importlib.util.spec_from_file_location("run_parity", RUN_PARITY)
assert _spec is not None and _spec.loader is not None
run_parity = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(run_parity)


class LoadJson(unittest.TestCase):
    def load(self, text: str):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "fixture.json"
            path.write_text(text, encoding="utf-8")
            return run_parity.load_json(path)

    def test_object_comes_back(self):
        self.assertEqual(self.load('{"cases": [1]}'), {"cases": [1]})

    def test_non_object_is_rejected_with_the_file_named(self):
        for text, kind in (("[1, 2]", "list"), ('"text"', "str"), ("3", "int"), ("null", "NoneType")):
            with self.subTest(text=text), self.assertRaises(ValueError) as caught:
                self.load(text)
            self.assertIn("fixture.json: expected a JSON object", str(caught.exception))
            self.assertIn(kind, str(caught.exception))


if __name__ == "__main__":
    unittest.main()
