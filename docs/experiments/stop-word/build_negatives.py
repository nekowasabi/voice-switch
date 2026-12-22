#!/usr/bin/env python3
"""Build a deterministic negative evaluation manifest from real superwhisper recordings."""

from __future__ import annotations

import argparse
import json
import random
import re
import wave
from pathlib import Path
from typing import Any


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--recordings-dir",
        type=Path,
        default=Path.home() / "Documents" / "superwhisper" / "recordings",
        help="Directory containing per-recording subdirectories with meta.json and .wav",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("docs/experiments/stop-word/data/negatives.jsonl"),
        help="Output JSONL manifest path",
    )
    parser.add_argument("--count", type=int, default=100, help="Maximum negative clips to include")
    parser.add_argument("--seed", type=int, default=20261222, help="Deterministic shuffle seed")
    parser.add_argument(
        "--stop-words",
        type=str,
        default="ed,ストップ,すとっぷ,入力ストップ",
        help="Comma-separated tokens to exclude from negatives",
    )
    parser.add_argument("--min-duration-sec", type=float, default=1.0, help="Minimum WAV duration")
    return parser.parse_args()


def contains_stop_token(text: str, tokens: list[str]) -> bool:
    lowered = text.lower()
    for token in tokens:
        t = token.strip().lower()
        if not t:
            continue
        if t.isascii() and t.isalpha():
            if re.search(rf"(?<![a-z0-9]){re.escape(t)}(?![a-z0-9])", lowered):
                return True
        elif t in lowered:
            return True
    return False


def wav_duration_sec(path: Path) -> float | None:
    try:
        with wave.open(str(path), "rb") as wf:
            frame_rate = wf.getframerate()
            if frame_rate <= 0:
                return None
            return wf.getnframes() / float(frame_rate)
    except (OSError, wave.Error):
        return None


def find_wav(folder: Path) -> Path | None:
    wavs = sorted(folder.glob("*.wav"))
    return wavs[0] if wavs else None


def main() -> int:
    args = parse_args()
    recordings_dir: Path = args.recordings_dir.expanduser()
    out_path: Path = args.out
    tokens = [t.strip() for t in args.stop_words.split(",") if t.strip()]

    if not recordings_dir.is_dir():
        print(f"error: recordings directory not found: {recordings_dir}")
        return 1

    candidates: list[dict[str, Any]] = []
    skipped_missing_wav = 0
    skipped_short = 0
    skipped_stop_hit = 0
    skipped_bad_meta = 0

    for meta_path in sorted(recordings_dir.glob("*/meta.json")):
        folder = meta_path.parent
        wav_path = find_wav(folder)
        if wav_path is None:
            skipped_missing_wav += 1
            continue
        try:
            meta_obj: Any = json.loads(meta_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            skipped_bad_meta += 1
            continue
        if not isinstance(meta_obj, dict):
            skipped_bad_meta += 1
            continue

        texts: list[str] = []
        for key in ("rawResult", "result", "llmResult"):
            val = meta_obj.get(key)
            if isinstance(val, str) and val.strip():
                texts.append(val)
        if any(contains_stop_token(t, tokens) for t in texts):
            skipped_stop_hit += 1
            continue

        duration = wav_duration_sec(wav_path)
        if duration is None or duration < args.min_duration_sec:
            skipped_short += 1
            continue

        candidates.append(
            {
                "id": f"neg_real_{folder.name}",
                "path": str(wav_path.resolve()),
                "category": "neg_real",
                "expected_word": None,
                "duration_sec": round(duration, 3),
            }
        )

    rng = random.Random(args.seed)
    rng.shuffle(candidates)
    selected = candidates[: max(0, args.count)]
    dev_count = int(round(len(selected) * 0.7))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    lines: list[str] = []
    for idx, item in enumerate(selected):
        split = "dev" if idx < dev_count else "heldout"
        record = {
            "id": item["id"],
            "path": item["path"],
            "split": split,
            "category": item["category"],
            "expected_word": item["expected_word"],
            "duration_sec": item["duration_sec"],
        }
        lines.append(json.dumps(record, ensure_ascii=False))

    out_path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
    heldout_count = len(selected) - dev_count
    print(
        f"wrote {len(selected)} negatives to {out_path} "
        f"(dev={dev_count}, heldout={heldout_count}, pool={len(candidates)}, "
        f"skipped_stop={skipped_stop_hit}, skipped_short={skipped_short}, "
        f"skipped_missing_wav={skipped_missing_wav}, skipped_bad_meta={skipped_bad_meta})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
