#!/usr/bin/env python3
"""Interactive recorder for natural positive and hard-negative stop-word clips."""

from __future__ import annotations

import argparse
import json
import random
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

FFMPEG = "/opt/homebrew/bin/ffmpeg"


@dataclass(frozen=True)
class PromptSpec:
    category: str
    expected_word: str | None
    text: str


PROMPT_TEMPLATES: dict[str, tuple[str | None, list[str]]] = {
    "pos_ed_tail": (
        "ed",
        [
            "今日の予定をまとめて ed",
            "この修正を確認して ed",
            "明日の朝までに送ります ed",
            "いったんメモに残しておく ed",
            "会議の内容を要約して ed",
            "これで大丈夫だと思います ed",
            "あとで見返すように保存 ed",
            "ちょっと調べてから返すよ ed",
            "ここの表現を直してほしい ed",
            "そのまま進めてもらっていい ed",
        ],
    ),
    "pos_ed_pause": (
        "ed",
        [
            "確認します。ed",
            "これで送って。ed",
            "メモしておいて。ed",
            "今日はここまでにしよう。ed",
            "ちょっと考えさせて。ed",
            "問題なさそう。ed",
            "あとで対応します。ed",
            "それを試してみよう。ed",
            "いったん保留で。ed",
            "了解しました。ed",
        ],
    ),
    "pos_ed_solo": (
        "ed",
        ["ed（普段の声）"] * 4 + ["ed（小さめの声）"] * 3 + ["ed（早口）"] * 3,
    ),
    "pos_stop_tail": (
        "ストップ",
        [
            "ここまででいいかなストップ",
            "今日の作業ログを残してストップ",
            "このタスクを優先にするストップ",
            "次の議題に移りたいですストップ",
            "ちょっと待って確認するストップ",
            "そのまま下書きに保存ストップ",
            "分かりましたお願いしますストップ",
            "昨日の続きから始めようストップ",
            "このエラーの原因を調べてストップ",
            "だいたい方針は固まったストップ",
        ],
    ),
    "pos_stop_pause": (
        "ストップ",
        [
            "これ送って。ストップ",
            "了解です。ストップ",
            "一旦ここまで。ストップ",
            "確認お願いします。ストップ",
            "メモに残して。ストップ",
            "ちょっと休憩しよう。ストップ",
            "問題ありません。ストップ",
            "明日またやろう。ストップ",
            "その案でいこう。ストップ",
            "ありがとう。ストップ",
        ],
    ),
    "pos_stop_solo": (
        "ストップ",
        ["ストップ（普段の声）"] * 4
        + ["ストップ（小さめの声）"] * 3
        + ["ストップ（早口）"] * 3,
    ),
    "hard_neg_ed": (
        None,
        [
            "はい、いいです",
            "この設定でいいで",
            "IDを確認します",
            "CDを聞いています",
            "PDFを開いてください",
            "今ちょうど作業している",
            "EDという言葉を説明します",
            "いいでしょ、これで",
            "LEDライトを買いたい",
            "eedみたいな音です",
        ],
    ),
    "hard_neg_stop": (
        None,
        [
            "ストップウォッチを計ります",
            "今日はストップ高でした",
            "ドアストッパーを置いた",
            "タスクをリストアップする",
            "在庫のストックを確認する",
            "ストップって書いておいて",
            "ストップ、あ、やっぱりやめて",
            "バスストップで待っています",
            "ストップボタンは押さないで",
            "ノンストップで走りました",
        ],
    ),
}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list-devices", action="store_true", help="List AVFoundation audio devices")
    parser.add_argument("--device", type=str, default="0", help="AVFoundation audio device index or name")
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path("docs/experiments/stop-word/data/wav"),
        help="Directory for recorded 16 kHz mono WAV files",
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=Path("docs/experiments/stop-word/data/recorded.jsonl"),
        help="Output JSONL manifest path (resumes existing entries)",
    )
    parser.add_argument(
        "--per-category",
        type=int,
        default=10,
        help="Number of prompts to record per category",
    )
    parser.add_argument("--seed", type=int, default=20261222, help="Seed for dev/heldout split assignment")
    return parser.parse_args()


def list_devices() -> int:
    proc = subprocess.run(
        [FFMPEG, "-f", "avfoundation", "-list_devices", "true", "-i", ""],
        capture_output=True,
        text=True,
        check=False,
    )
    sys.stdout.write(proc.stderr)
    return 0


def load_existing_ids(manifest: Path) -> set[str]:
    if not manifest.is_file():
        return set()
    seen: set[str] = set()
    for line in manifest.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(obj, dict) and isinstance(obj.get("id"), str):
            seen.add(obj["id"])
    return seen


def build_prompt_queue(per_category: int, seed: int) -> list[tuple[str, str, PromptSpec]]:
    rng = random.Random(seed)
    queue: list[tuple[str, str, PromptSpec]] = []
    for category, (expected, texts) in PROMPT_TEMPLATES.items():
        count = min(per_category, len(texts))
        indices = list(range(count))
        rng.shuffle(indices)
        dev_set = set(indices[: int(round(count * 0.7))])
        for idx in range(count):
            item_id = f"{category}_{idx + 1:02d}"
            split = "dev" if idx in dev_set else "heldout"
            queue.append((item_id, split, PromptSpec(category=category, expected_word=expected, text=texts[idx])))
    return queue


def record_one(device: str, wav_path: Path) -> bool:
    wav_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        FFMPEG,
        "-y",
        "-loglevel",
        "error",
        "-f",
        "avfoundation",
        "-i",
        f":{device}",
        "-ac",
        "1",
        "-ar",
        "16000",
        "-c:a",
        "pcm_s16le",
        str(wav_path),
    ]
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    try:
        input("  録音中... 話し終わったら Enter で停止 > ")
    except EOFError:
        pass
    if proc.stdin is not None:
        try:
            proc.stdin.write(b"q\n")
            proc.stdin.flush()
        except OSError:
            pass
    try:
        _, stderr_bytes = proc.communicate(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        _, stderr_bytes = proc.communicate()
        print("  ffmpeg が応答せず強制終了しました")
        return False
    if proc.returncode != 0 or not wav_path.is_file() or wav_path.stat().st_size <= 44:
        err = stderr_bytes.decode("utf-8", errors="replace").strip()
        print(f"  録音失敗: {err or 'empty wav'}")
        return False
    return True


def main() -> int:
    args = parse_args()
    if args.list_devices:
        return list_devices()

    manifest: Path = args.manifest
    out_dir: Path = args.out_dir
    existing = load_existing_ids(manifest)
    queue = build_prompt_queue(args.per_category, args.seed)
    remaining = [entry for entry in queue if entry[0] not in existing]
    print(f"残り {len(remaining)} / {len(queue)} 件（既存 {len(existing)} 件はスキップ）")
    print("語尾の D や「プ」を強調せず、普段の会話・独り言と同じトーンで話してください。")

    manifest.parent.mkdir(parents=True, exist_ok=True)
    for pos, (item_id, split, spec) in enumerate(remaining, start=1):
        wav_path = out_dir / f"{item_id}.wav"
        print(f"\n[{pos}/{len(remaining)}] {item_id} ({spec.category}, split={split})")
        print(f"  文言: {spec.text}")
        while True:
            cmd = input("  Enter で録音開始 / s=スキップ / q=終了 > ").strip().lower()
            if cmd == "q":
                print("終了しました。")
                return 0
            if cmd == "s":
                break
            if not record_one(args.device, wav_path):
                continue
            action = input("  [Enter=保存 / r=録り直し / s=スキップ / q=終了] > ").strip().lower()
            if action == "r":
                continue
            if action == "s":
                wav_path.unlink(missing_ok=True)
                break
            if action == "q":
                wav_path.unlink(missing_ok=True)
                print("終了しました。")
                return 0
            record = {
                "id": item_id,
                "path": str(wav_path.resolve()),
                "split": split,
                "category": spec.category,
                "expected_word": spec.expected_word,
                "prompt": spec.text,
            }
            with manifest.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(record, ensure_ascii=False) + "\n")
            print(f"  保存: {wav_path}")
            break
    print("\n全プロンプト完了。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
