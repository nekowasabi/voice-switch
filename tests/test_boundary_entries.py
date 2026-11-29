"""The journal boundary lock fails on a new parse site and passes when code moves inside an allowed one."""

import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_entries as b


class PythonSites(unittest.TestCase):
    def scopes(self, source):
        return {scope for scope, _ in b.python_parse_sites(source)}

    def test_new_helper_and_aliases_are_seen(self):
        self.assertEqual(self.scopes("import json\ndef helper(s):\n    return json.loads(s)\n"), {"helper"})
        self.assertEqual(self.scopes("from json import loads\n"), {"<module>"})
        self.assertEqual(self.scopes("import json as j\n"), {"<module>"})
        self.assertEqual(self.scopes("import json\nD = json.JSONDecoder()\n"), {"<module>"})

    def test_writers_are_not_parsers(self):
        self.assertEqual(self.scopes("import json\ndef f(x):\n    try:\n        return json.dumps(x)\n    except json.JSONDecodeError:\n        pass\n"), set())

    def test_moving_inside_an_entry_keeps_its_scope(self):
        moved = "import json\ndef parse_line(line):\n    x = 1\n    if x:\n        return [json.loads(\n            line)]\n"
        self.assertEqual(self.scopes(moved), {"parse_line"})


class SwiftSites(unittest.TestCase):
    def scopes(self, source):
        return {scope for scope, _ in b.swift_decode_sites(source)}

    def test_new_function_and_decoder_variable_are_seen(self):
        src = "struct TriageFiles {\n    func loadMore(d: JSONDecoder, data: Data) -> [TriageProposal] {\n        (try? d.decode([TriageProposal].self, from: data)) ?? []\n    }\n}\n"
        self.assertEqual(self.scopes(src), {"TriageFiles.loadMore"})

    def test_strings_comments_and_container_decodes_are_ignored(self):
        src = 'struct A: Decodable {\n    init(from c: Decoder) throws { _ = try c.singleValueContainer().decode(String.self) }\n    // JSONDecoder().decode(X.self, from: d)\n    let s = "{ \\(JSONDecoder.self) }"\n    let t = #"JSONSerialization.jsonObject"#\n}\n'
        self.assertEqual(self.scopes(src), set())

    def test_closures_inside_a_function_keep_its_scope(self):
        src = "struct TriageFiles {\n    func read() {\n        let rows = lines.map { line in\n            if true { _ = try? decoder.decode(Row.self, from: line) }\n        }\n    }\n}\n"
        self.assertEqual(self.scopes(src), {"TriageFiles.read"})

    def test_init_calls_and_class_funcs_keep_the_function_scope(self):
        src = "struct T {\n    func read() {\n        let u = URL.init(fileURLWithPath: p)\n        _ = try? JSONDecoder().decode(R.self, from: d)\n    }\n    class func load() { let a = try? JSONDecoder().decode(R.self, from: d) }\n}\n"
        self.assertEqual(self.scopes(src), {"T.read", "T.load"})


class Tree(unittest.TestCase):
    def test_today_passes(self):
        self.assertEqual(b.check(), 0)


if __name__ == "__main__":
    unittest.main()
