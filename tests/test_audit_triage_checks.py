"""Runs the audit regression checks of .claude/skills/verify-audit-fixes/triage_checks.py in the every-change check."""
import contextlib
import importlib.util
import io
import unittest
from pathlib import Path

_PATH = Path(__file__).resolve().parents[1] / ".claude/skills/verify-audit-fixes/triage_checks.py"
_SPEC = importlib.util.spec_from_file_location("triage_checks", _PATH)
checks = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(checks)


class AuditTriageChecks(unittest.TestCase):
    def test_context_run_does_not_reuse_no_context_cache(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            status = checks.cache()
        self.assertEqual(status, 0, out.getvalue())


if __name__ == "__main__":
    unittest.main()
