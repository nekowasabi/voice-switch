#!/usr/bin/env python3
"""Paste-time dictionary: feed speech to the real binary and read what landed in a TextEdit document."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
BINARY = ROOT / ".build/release/voice-switch"
EVIDENCE = Path.home() / "Library/Caches/voice-switch-verify/evidence"
MODES = Path.home() / "Documents/superwhisper/modes"
TEXTEDIT = "com.apple.TextEdit"
SPOKEN = "明日の会議の資料を作ってください"
# Longest key first (明日の会議 over 会議), no second pass (打合せ stays), and an unbalanced 「 that would cancel the
# sticky Return if delivery were judged on the replaced text.
RULES = {"会議": "「会議", "明日の会議": "翌日の「打合せ", "打合せ": "再置換", "資料": "書類"}
SETTLE_SECONDS = 15
CASES = {
    "paste": ("音声入力", "paste", "file handoff: delivery=paste"),
    "sticky": ("固定入力", "sticky", "superwhisper run: result"),
    "paste-local": ("音声入力", "paste", "superwhisper handoff: not dispatched"),
    "sticky-local": ("固定入力", "sticky", "superwhisper handoff: not dispatched"),
}


class Inconclusive(Exception):
    """The run could not reach the behavior under test."""


def run(*args: str) -> str:
    return subprocess.run(args, capture_output=True, text=True, timeout=30, check=True).stdout.strip()


def apple(script: str) -> str:
    return run("osascript", "-e", script)


def idle_seconds() -> float:
    found = re.search(r'"HIDIdleTime" = (\d+)', run("ioreg", "-c", "IOHIDSystem", "-r", "-d", "1"))
    return int(found.group(1)) / 1e9 if found else 0.0


def running(name: str) -> bool:
    return subprocess.run(["pgrep", "-x", name], stdout=subprocess.DEVNULL, check=False).returncode == 0


def locked() -> bool:
    return '"IOConsoleLocked" = Yes' in run("ioreg", "-n", "Root", "-d1")


def mode_key(*, language_model: bool) -> str | None:
    """Return a Superwhisper mode with auto-paste off, with or without a language model."""
    for path in sorted(MODES.glob("*.json")):
        mode = json.loads(path.read_text(encoding="utf-8"))
        if mode.get("autoPaste") is False and bool(mode.get("languageModelID")) == language_model:
            return str(mode["key"])
    return None


def doctor() -> int:
    checks = {
        "the screen is unlocked": not locked(),
        "binary (run: verify.py build)": BINARY.is_file(),
        "say voice Kyoko": "Kyoko " in run("say", "-v", "?"),
        "superwhisper is running (paste, sticky)": running("superwhisper"),
        "superwhisper mode: auto-paste off, no language model (paste, sticky)": mode_key(language_model=False) is not None,
        "superwhisper mode: auto-paste off, language model (paste-local)": mode_key(language_model=True) is not None,
        "TextEdit answers AppleScript": apple(f'return id of application id "{TEXTEDIT}"') == TEXTEDIT,
    }
    for name, ok in checks.items():
        print("ok  " if ok else "FAIL", name)
    return 0 if all(checks.values()) else 1


def config(case: str, journal: Path) -> dict[str, object]:
    dictation: dict[str, object] = {
        "journalDir": str(journal), "endSilenceMs": 1500, "startTimeoutMs": 5000, "maxSeconds": 30,
        "transcriptReplacements": RULES,
    }
    if not case.endswith("-local"):
        # The list form, with a spoken form that is not said before the one that is.
        dictation["transcriptReplacements"] = [{"before": ["言わない" + before, before], "after": after} for before, after in RULES.items()]
    if case == "paste-local":
        # An unprotected language-model mode is refused before anything is opened, so the local recognizer pastes.
        dictation["pasteMode"] = mode_key(language_model=True)
    elif case == "sticky-local":
        dictation["superwhisperMode"] = "vs-verify-missing"
    else:
        dictation["pasteMode"] = dictation["superwhisperMode"] = mode_key(language_model=False)
    return {
        "wakeWords": ["音声入力"], "locale": "ja_JP", "command": "false", "dictation": dictation,
        "macOS": {"stickyTarget": True, "stickyWakeWords": ["固定入力"], "stickyEnterApps": [TEXTEDIT]},
    }


def wait_until_untouched() -> None:
    for _ in range(300):
        # Why: TextEdit never answers behind a locked screen, and nobody touching the keyboard looks like idle (2026-12-24).
        if locked():
            raise Inconclusive("the screen is locked")
        if idle_seconds() >= SETTLE_SECONDS:
            return
        time.sleep(1)
    raise Inconclusive("the keyboard or mouse stayed in use for 5 minutes")


def simulate(case: str, out: Path) -> str:
    """Run one utterance with an empty document in front; return the text the document ends with."""
    word = CASES[case][0]
    run("say", "-v", "Kyoko", "-o", str(out / "input.aiff"), f"[[slnc 800]]{word}[[slnc 1500]]{SPOKEN}。")
    (out / "config.json").write_text(json.dumps(config(case, out / "journal.jsonl"), ensure_ascii=False), encoding="utf-8")
    document = out / f"{out.parent.name}-{case}.txt"
    document.touch()
    # An empty tmux directory: pane routing must not find, or type into, the user's panes.
    (out / "tmux").mkdir()
    env = {name: value for name, value in os.environ.items() if name not in {"TMUX", "TYPESAFE_API_KEY", "JEV_API_KEY"}}
    env |= {"VOICE_SWITCH_CONFIG": str(out / "config.json"), "SIMULATE_REALTIME": "1", "TMUX_TMPDIR": str(out / "tmux")}
    tell = f'tell application id "{TEXTEDIT}" to '
    wait_until_untouched()
    front = apple('tell application "System Events" to return bundle identifier of first process whose frontmost is true')
    was_running = running("TextEdit")
    run("open", "-b", TEXTEDIT, str(document))
    try:
        time.sleep(2)
        if apple(tell + "return frontmost") != "true" or apple(tell + f'return text of document "{document.name}"'):
            raise Inconclusive("the empty test document is not in front")
        with (out / "stdout.txt").open("w", encoding="utf-8") as log:
            process = subprocess.Popen([str(BINARY), "--simulate", str(out / "input.aiff")], stdout=log, stderr=log, env=env)
            try:
                process.wait(timeout=90)
            finally:
                if process.poll() is None:
                    process.kill()
        # osascript ends its output with one newline of its own.
        return subprocess.run(["osascript", "-e", tell + f'return text of document "{document.name}"'],
                              capture_output=True, text=True, timeout=30, check=True).stdout.removesuffix("\n")
    finally:
        try:
            apple(tell + f'close document "{document.name}" saving no')
        finally:
            # Why: a TextEdit that stopped answering ignores "quit" too, and used to stay open after the drive.
            if not was_running:
                subprocess.run(["killall", "TextEdit"], check=False)
            if front != TEXTEDIT:
                run("open", "-b", front)


def judge(case: str, out: Path, body: str) -> None:
    """Fail unless the document has the replaced text and the journal has the spoken text."""
    _, delivery, marker = CASES[case]
    trace = (out / "stdout.txt").read_text(encoding="utf-8")
    journal = out / "journal.jsonl"
    rows = [json.loads(line) for line in journal.read_text(encoding="utf-8").splitlines()] if journal.exists() else []
    if len(rows) != 1:
        raise Inconclusive(f"{len(rows)} journal rows, expected 1")
    original = str(rows[0]["text"])
    wanted = original.replace("明日の会議", RULES["明日の会議"]).replace("資料", RULES["資料"])
    if delivery == "sticky":
        wanted += "\n"
    result = {"original": original, "wanted": wanted, "document": body, "delivery": rows[0].get("delivery")}
    (out / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=1), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False))
    if original.count("明日の会議") != 1 or original.count("資料") != 1:
        raise Inconclusive("the recognizer did not return the spoken words, or the journal has the replaced text")
    if trace.count(marker) != 1:
        raise Inconclusive(f"this run did not take the {case} path")
    if body != wanted or result["delivery"] != delivery:
        raise AssertionError("the document is not the replaced text, or the delivery differs")


def drive(cases: list[str]) -> int:
    root = EVIDENCE / time.strftime("paste-dictionary-%Y%m%d-%H%M%S")
    worst = 0
    for case in cases:
        out = root / case
        out.mkdir(parents=True)
        try:
            judge(case, out, simulate(case, out))
            print("PASS", case, flush=True)
        except AssertionError as error:
            print("FAIL", case, error, flush=True)
            worst = 1
        except (Inconclusive, subprocess.SubprocessError) as error:
            print("INCONCLUSIVE", case, error, flush=True)
            worst = max(worst, 2) if worst != 1 else 1
    print("evidence", root)
    return worst


def main(args: list[str]) -> int:
    if args == ["build"]:
        return subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT)], check=False).returncode
    if args == ["doctor"]:
        return doctor()
    if args[:1] == ["drive"] and set(args[1:]) <= CASES.keys():
        return drive(args[1:] or list(CASES))
    print("usage: verify.py build | doctor | drive [" + "] [".join(CASES) + "]")
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
