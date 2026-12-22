"""Guard hot paths against full-buffer scans and uncached icon lookups."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests" / "parity"))
from run_parity import SourceTree, extract_braced_body

FORBIDDEN_IN_CONSUME: tuple[tuple[str, str], ...] = (
    (
        "SpeechGate.voicedWindows(",
        "use incremental SileroStream / Listener.DirectVoiceState.voicedWindowCount",
    ),
    (
        "SpeechGate.probabilities(",
        "use incremental SileroStream",
    ),
    (
        "NoWakePolicy.activeSampleCount(",
        "use incremental Listener.DirectVoiceState.activeSampleCount",
    ),
)

FORBIDDEN_IN_TRIAGE_RENDER: tuple[tuple[str, str], ...] = (
    (
        "NSWorkspace.shared.icon(",
        "cache app icons outside TriagePanel.render",
    ),
)


def forbidden_realtime_calls(
    root: Path, overrides: dict[str, str] | None = None,
) -> list[str]:
    """Return violations found inside Listener.consume and TriagePanel.render."""
    repo = SourceTree(root, overrides or {})
    violations: list[str] = []

    mac_path = "Sources/voice-switch/MacApp.swift"
    consume_body = extract_braced_body(
        repo.code(mac_path), r"private func consume[^\{]*\{",
    )
    for call, advice in FORBIDDEN_IN_CONSUME:
        if call in consume_body:
            violations.append(f"{mac_path} Listener.consume calls {call} ({advice})")

    panel_path = "Sources/voice-switch/TriagePanel.swift"
    render_body = extract_braced_body(
        repo.code(panel_path), r"private func render[^\{]*\{",
    )
    for call, advice in FORBIDDEN_IN_TRIAGE_RENDER:
        if call in render_body:
            violations.append(
                f"{panel_path} TriagePanel.render calls {call} ({advice})",
            )

    return violations


class RealtimeFrameBudgetTests(unittest.TestCase):
    """Ensure 30 ms audio loops and UI renders avoid known O(T^2) regressions."""

    def test_realtime_frame_loop_has_no_full_buffer_scans(self) -> None:
        self.assertEqual(forbidden_realtime_calls(ROOT), [])

    def test_detects_full_buffer_voiced_windows_in_consume(self) -> None:
        path = "Sources/voice-switch/MacApp.swift"
        original = (ROOT / path).read_text(encoding="utf-8")
        needle = "private func consume(_ stream: AsyncStream<CaptureFrame>) async {"
        self.assertIn(needle, original)
        mutated = original.replace(
            needle,
            f"{needle}\n        _ = try? SpeechGate.voicedWindows([])",
            1,
        )
        found = forbidden_realtime_calls(ROOT, {path: mutated})
        self.assertTrue(
            any("SpeechGate.voicedWindows(" in item for item in found),
            found,
        )

    def test_detects_full_buffer_active_sample_count_in_consume(self) -> None:
        path = "Sources/voice-switch/MacApp.swift"
        original = (ROOT / path).read_text(encoding="utf-8")
        needle = "private func consume(_ stream: AsyncStream<CaptureFrame>) async {"
        self.assertIn(needle, original)
        mutated = original.replace(
            needle,
            f"{needle}\n        _ = NoWakePolicy.activeSampleCount([])",
            1,
        )
        found = forbidden_realtime_calls(ROOT, {path: mutated})
        self.assertTrue(
            any("NoWakePolicy.activeSampleCount(" in item for item in found),
            found,
        )

    def test_detects_uncached_icon_lookup_in_triage_panel_render(self) -> None:
        path = "Sources/voice-switch/TriagePanel.swift"
        original = (ROOT / path).read_text(encoding="utf-8")
        needle = "private func render(_ window: NSPanel) {"
        self.assertIn(needle, original)
        mutated = original.replace(
            needle,
            f'{needle}\n        _ = NSWorkspace.shared.icon(forFile: "/Applications/Mail.app")',
            1,
        )
        found = forbidden_realtime_calls(ROOT, {path: mutated})
        self.assertTrue(
            any("NSWorkspace.shared.icon(" in item for item in found),
            found,
        )
