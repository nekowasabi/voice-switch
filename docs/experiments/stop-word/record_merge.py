#!/usr/bin/env python3
"""Say sample sentences to the running VoiceSwitch and check the pasted text for merge duplicates and gaps."""

from __future__ import annotations

import argparse
import json
import select
import sys
import termios
import time
import unicodedata
from datetime import datetime, timezone
from difflib import SequenceMatcher
from pathlib import Path

CONFIG = Path("~/.config/voice-switch/config.json").expanduser()
LOG = Path("~/Library/Logs/voice-switch.log").expanduser()
RESULTS = Path(__file__).parent / "results" / "merge.jsonl"
KANJI_DIGITS = str.maketrans("〇一二三四五六七八九", "0123456789")
RUN = 3  # letters; a shorter difference is a misrecognition, not a merge fault

# The merge seam falls about 1 to 4 s after speech starts, so repeats and pauses sit there.
SAMPLES = {
    "seam": [
        "パラレル側の調査が先にまとまりました。Xの結果は届き次第、続けてお送りします。",
        "昔々あるところに、おじいさんとおばあさんが住んでいました。",
        "ケーブルは特に買う必要がありません。おすすめは背面の端子に直接つなぐ方法です。",
        "おはようございます。自動マージの横展開と、コードベースの改善を進めましょう。",
        "全員で使ったら、下手すると一日で上限に届いてしまいそうです。",
        "来月の旅行の予定は、まだ決まっていません。",
        "この資料を印刷して、会議室に持ってきてください。",
        "新しい機能のテストを始めました。結果は明日報告します。",
    ],
    "similar": [
        "明日の会議は中止です。来週の会議も中止です。",
        "赤いボタンを押してください。次に青いボタンを押してください。",
        "一つ目の案は費用が安いです。二つ目の案は費用が高いです。",
        "右に曲がって、まっすぐ行って、また右に曲がってください。",
    ],
    "number": [
        "担当は田中さんです。佐藤さんは来週から参加します。",
        "参加費は三千円です。懇親会費は五千円です。",
        "会議は十時に始まります。資料は九時までに送ってください。",
        "部屋番号は七〇二です。鍵は受付で受け取ってください。",
    ],
    "short": [
        "確認しました。",
        "今日はいい天気ですね。",
        "お疲れさまでした。また明日。",
        "少し待ってください。",
    ],
}


def letters(text: str) -> str:
    folded = unicodedata.normalize("NFKC", text).casefold()
    # Why: the samples spell numbers in kanji and the recognizers in digits.
    folded = folded.replace("三千", "3000").replace("五千", "5000").replace("十時", "10時").translate(KANJI_DIGITS)
    return "".join(c for c in folded if c == "ー" or unicodedata.category(c)[0] in "LN")


def repeats(expected: str, actual: str) -> list[str]:
    """Runs of letters that occur more often than in the sample."""
    found: list[str] = []
    start = 0
    while start + RUN <= len(actual):
        end = start + RUN
        if actual.count(actual[start:end]) <= max(1, expected.count(actual[start:end])):
            start += 1
            continue
        while end < len(actual) and actual.count(actual[start : end + 1]) > max(1, expected.count(actual[start : end + 1])):
            end += 1
        if actual[start:end] not in found:
            found.append(actual[start:end])
        start = end
    return found


def gaps(expected: str, actual: str) -> list[str]:
    """Runs of the sample that are missing and not replaced by other letters."""
    return [
        expected[a:b]
        for tag, a, b, c, d in SequenceMatcher(None, expected, actual, autojunk=False).get_opcodes()
        if tag in ("delete", "replace") and (b - a) - (d - c) >= RUN
    ]


def judge(expected: str, actual: str, stops: list[str]) -> list[str]:
    want, got = letters(expected), letters(actual)
    faults = [f"重複「{r}」" for r in repeats(want, got)] + [f"欠落「{g}」" for g in gaps(want, got)]
    if any(got.endswith(s[:n]) and not want.endswith(s[:n]) for s in map(letters, stops) for n in range(2, len(s) + 1)):
        faults.append("停止語の残り")
    return faults


def journal_rows(directory: Path) -> list[dict[str, object]]:
    rows = []
    for path in sorted([directory] if directory.is_file() else directory.glob("*.jsonl"))[-2:]:
        for line in path.read_text(encoding="utf-8").splitlines():
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                continue  # the app may be writing this line right now
    return rows


def is_take(row: dict[str, object], expected: str) -> bool:
    """A take that ended on silence is merged and journaled but not pasted. Background speech ends that way too."""
    if row.get("endReason") != "Silence":
        return True
    return SequenceMatcher(None, letters(expected), letters(str(row.get("text", ""))), autojunk=False).ratio() >= 0.5


def wait_for_row(directory: Path, seen: set[object], timeout: float, expected: str) -> dict[str, object] | str:
    """The journal row of this take, or what the user typed instead ("" = say it again, "q" = quit)."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        fresh = [r for r in journal_rows(directory) if r.get("id") not in seen and is_take(r, expected)]
        if fresh:
            return fresh[-1]
        if select.select([sys.stdin], [], [], 0.3)[0]:
            typed = sys.stdin.readline()
            if not typed or typed.strip().lower() in ("", "q"):  # anything else is text VoiceSwitch pasted
                return typed.strip().lower() if typed else "q"
    print("  時間切れです。")
    return ""


def merge_log(session: object, offset: int) -> list[str]:
    with LOG.open("rb") as file:
        file.seek(offset)
        lines = file.read().decode("utf-8", errors="replace").splitlines()
    return [line.split(" ", 1)[1] for line in lines if "wake merge:" in line and f"sid={session}" in line]


def ask(prompt: str) -> str:
    # Why: VoiceSwitch pastes into this terminal, and that text must not answer the next question.
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    return input(prompt).strip().lower()


def self_test() -> int:
    said = SAMPLES["seam"][0]
    assert judge(said, "パラレル側の調査が先にまとまりました。 Xの結果は。xの結果次第、続けてお送りします。", ["ストップ"])[0].startswith("重複")
    assert judge(said, said, ["ストップ"]) == []
    assert judge(said, said + "スト", ["ストップ"]) == ["停止語の残り"]
    assert judge(said, "パラレル側の調査が先にまとまりました。", ["ストップ"])[0].startswith("欠落")
    assert judge("参加費は三千円です。懇親会費は五千円です。", "参加費は 3000円です。懇親会費は5000円です。", ["ストップ"]) == []
    assert is_take({"endReason": "Silence", "text": said.replace("調査が", "調査の結果が")}, said)
    assert not is_take({"endReason": "Silence", "text": "今日のお昼は何にしようかな。"}, said)
    assert is_take({"endReason": "StandaloneStop", "text": "別の文"}, said)
    for texts in SAMPLES.values():
        for text in texts:
            assert judge(text, text, ["ed", "ストップ"]) == [], text
    print("PASS self-test")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=1, help="Times to say every sentence (4 rounds = 80 takes)")
    parser.add_argument("--timeout", type=float, default=60, help="Seconds to wait for each result")
    parser.add_argument("--self-test", action="store_true", help="Check the judge without a microphone")
    args = parser.parse_args()
    if args.self_test:
        return self_test()

    config = json.loads(CONFIG.read_text(encoding="utf-8"))
    journal = (config.get("dictation") or {}).get("journalDir")
    if not journal:
        print("config.json の dictation.journalDir が空です。結果を読めません。")
        return 2
    directory = Path(journal).expanduser()
    stops = config.get("stopWords") or ["ストップ"]
    takes = [(kind, text) for _ in range(args.rounds) for kind, texts in SAMPLES.items() for text in texts]
    RESULTS.parent.mkdir(parents=True, exist_ok=True)
    print(f"{len(takes)} 件。この画面を前面にしたまま、文を読んだら間を空けずに「ストップ」と言ってください。")
    tally: dict[str, int] = {"OK": 0, "NG": 0}
    number = 0
    while number < len(takes):
        kind, text = takes[number]
        number += 1
        print(f"\n[{number}/{len(takes)}] {kind}\n  {text}")
        answer = ask("  Enter=開始 / s=スキップ / q=終了 > ")
        if answer == "q":
            break
        if answer == "s":
            continue
        seen = {r.get("id") for r in journal_rows(directory)}
        offset = LOG.stat().st_size
        print("  話してください… (Enter=やり直し / q=終了)", flush=True)
        row = wait_for_row(directory, seen, args.timeout, text)
        if row == "q":
            break
        if isinstance(row, str):
            print("  同じ文をもう一度出します。")
            number -= 1
            continue
        time.sleep(1)  # the paste and its log line follow the journal row
        actual = str(row.get("text", ""))
        faults = judge(text, actual, stops)
        log = merge_log(row.get("id"), offset)
        tally["NG" if faults else "OK"] += 1
        print(f"\n  {'NG ' + '、'.join(faults) if faults else 'OK'}\n  結果: {actual}")
        if row.get("endReason") == "Silence":
            print("  （「ストップ」の前に無音で終わったため、貼り付けはありません。つなぎ目の判定には使えます）")
        record = {"at": datetime.now(timezone.utc).isoformat(), "id": row.get("id"), "kind": kind, "expected": text,
                  "actual": actual, "faults": faults, "endReason": row.get("endReason"), "log": log}
        with RESULTS.open("a", encoding="utf-8") as file:
            file.write(json.dumps(record, ensure_ascii=False) + "\n")
    print("\n" + " / ".join(f"{name} {count}" for name, count in tally.items()) + f"\n記録: {RESULTS}")
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    return 1 if tally["NG"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
