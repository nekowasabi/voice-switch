"""The OS boundary lock fails on an unlisted call or a stale entry, on scratch trees, and passes today's tree."""

import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_os_entries as b

SWIFT = "struct Panes {\n    func fetch() {\n        let p = Process()\n        p.arguments = [\"list-panes\"]\n    }\n}\n"
CSHARP = "class Router\n{\n    static void Run() { Process.Start(\"wsl.exe\"); }\n}\n"
LISTED = {
    "process Sources/voice-switch/Panes.swift:Panes.fetch": "tmux list-panes",
    "process dotnet/VoiceSwitch.Windows/Router.cs:Router": "wsl.exe tmux",
}


class ScratchTree(unittest.TestCase):
    def run_check(self, files, registry=LISTED):
        """Exit code and stderr of check() on a temporary tree holding files ({relative path: text})."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for rel, text in files.items():
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_text(text, encoding="utf-8")
            err = io.StringIO()
            with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
                code = b.check(root, registry)
            return code, err.getvalue()

    def tree(self, swift=SWIFT, csharp=CSHARP, **extra):
        return {"Sources/voice-switch/Panes.swift": swift, "dotnet/VoiceSwitch.Windows/Router.cs": csharp, **extra}

    def test_listed_sites_pass(self):
        self.assertEqual(self.run_check(self.tree()), (0, ""))

    def test_new_process_in_another_function_fails_with_its_place(self):
        swift = SWIFT.replace("}\n}\n", "}\n    func kill() {\n        let q = Process()\n    }\n}\n")
        code, err = self.run_check(self.tree(swift=swift))
        self.assertEqual(code, 1)
        self.assertIn("Sources/voice-switch/Panes.swift:7: process call in Panes.kill", err)

    def test_each_swift_family_is_seen(self):
        for call in ("try Process.run(url, arguments: [])", "AXUIElementCreateApplication(pid)",
                     "AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v)", "CGEvent.tapCreate(tap: .cgSessionEventTap)",
                     "NSWorkspace.shared.open(url)", "NSAppleScript(source: s)", "posix_spawn(&pid, path, nil, nil, argv, nil)"):
            with self.subTest(call=call):
                swift = SWIFT.replace("}\n}\n", "}\n    func other() { _ = " + call + " }\n}\n")
                code, err = self.run_check(self.tree(swift=swift))
                self.assertEqual(code, 1)
                self.assertIn("Panes.other", err)

    def test_a_listed_declaration_that_starts_another_family_fails(self):
        swift = SWIFT.replace("let p = Process()", "let p = Process()\n        _ = AXIsProcessTrusted()")
        code, err = self.run_check(self.tree(swift=swift))
        self.assertEqual(code, 1)
        self.assertIn("ax call in Panes.fetch", err)

    def test_new_pinvoke_and_process_start_in_csharp_fail(self):
        native = "static class Native\n{\n    [DllImport(\"user32.dll\")]\n    static extern bool IsWindow(nint h);\n}\n"
        code, err = self.run_check(self.tree(**{"dotnet/VoiceSwitch.Windows.Core/Native.cs": native}))
        self.assertEqual(code, 1)
        self.assertIn("dotnet/VoiceSwitch.Windows.Core/Native.cs:3: pinvoke call in Native", err)
        code, err = self.run_check(self.tree(csharp=CSHARP + "class Other { void Go() { var p = new ProcessStartInfo(\"x\"); } }\n"))
        self.assertIn("process call in Other", err)

    def test_stale_entry_fails(self):
        code, err = self.run_check(self.tree(swift="struct Panes {\n    func fetch() {}\n}\n"))
        self.assertEqual(code, 1)
        self.assertIn("process Sources/voice-switch/Panes.swift:Panes.fetch: no longer makes this call", err)

    def test_moving_inside_a_listed_declaration_passes(self):
        swift = "struct Panes {\n    func fetch(done: () -> Bool = { true }) {\n        if done() {\n            [1].forEach { _ in _ = Process() }\n        }\n    }\n}\n"
        self.assertEqual(self.run_check(self.tree(swift=swift)), (0, ""))

    def test_strings_comments_types_tests_and_build_output_are_ignored(self):
        swift = SWIFT + "// let x = Process()\nlet s = \"NSWorkspace.shared.open(u)\"\nvar addr = AudioObjectPropertyAddress(mSelector: 0)\nlet id = AudioDeviceID(0)\n"
        tests = {"dotnet/VoiceSwitch.Windows.Tests/T.cs": "class T { void A() { Process.Start(\"x\"); } }\n",
                 "dotnet/VoiceSwitch.Windows/obj/G.cs": "class G { void A() { Process.Start(\"x\"); } }\n"}
        self.assertEqual(self.run_check(self.tree(swift=swift, **tests)), (0, ""))


class Tree(unittest.TestCase):
    def test_today_passes(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(b.check(), 0)


if __name__ == "__main__":
    unittest.main()
