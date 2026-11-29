import sys
from pathlib import Path
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_entries
import boundary_list
import boundary_os_entries

# One scratch file per shape the scanner has to get right; each decode, Process call and body is named after its scope.
SOURCE = '''
func handoff(_ x: Int, still: () -> Bool = { true }, nested: () -> Int = { { 1 }() }, cfg: Cfg = Cfg(Process())) async -> Int {
    let a = JSONDecoder()
    Process()
    func local() {}
    return 0
}
struct Outer {
    enum Inner {
        func deep() { _ = JSONDecoder(); _ = Process() }
    }
    var computed: Int {
        get { _ = JSONDecoder(); _ = Process(); return 1 }
    }
    let stored = 0
    func after() { let s = "\\({ "}" }())"; _ = JSONDecoder(); _ = Process() }
}
extension Outer.Inner where Self: Equatable {
    func viaExtension(_ f: (Int) -> Int = { $0 }) { _ = JSONDecoder(); _ = Process() }
}
'''
SCOPES = ["handoff", "Outer.Inner.deep", "Outer.computed", "Outer.after", "Outer.Inner.viaExtension"]
BODIES = {*SCOPES, "handoff.local"}


class SwiftScopeTest(unittest.TestCase):
    """Each of the three boundary checks keys a site in these shapes to its own declaration."""

    def test_decodes_are_keyed_to_their_declaration(self):
        self.assertEqual([scope for scope, _ in boundary_entries.swift_decode_sites(SOURCE)], SCOPES)

    def test_os_calls_are_keyed_to_their_declaration(self):
        # the Process() in handoff's default argument is a site of handoff too
        self.assertEqual([scope for _, scope, _ in boundary_os_entries.swift_sites(SOURCE)], ["handoff", *SCOPES])

    def test_every_body_is_an_entry_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Scratch.swift"
            path.write_text(SOURCE, encoding="utf-8")
            self.assertLessEqual(BODIES, boundary_list.swift_scopes(path))
            self.assertNotIn("Outer", boundary_list.swift_scopes(path))  # a type is not an entry


if __name__ == "__main__":
    unittest.main()
