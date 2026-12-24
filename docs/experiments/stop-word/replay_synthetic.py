"""Replay synthetic speech in which the stop word is not the end, or is. One line per case and variant on stdout.

python3 docs/experiments/stop-word/replay_synthetic.py --rep 2
Uses the macOS voice Kyoko and the listener setup of replay_recordings.py. "wrong" counts pastes decided while the speaker still
had words to say, "body" compares the text of the last paste (or the closing silence) with what was said.
"""
import argparse
import collections
import difflib
from pathlib import Path
import random
import sys

from replay_recordings import MS, RATE, ROOT, STOPS, classify, listen, room
from replay import utterance

BODY = "今日は天気がいいので公園まで散歩に行きます"
MORE = "という言葉を消してください"
# Pieces of (pause before in ms, text), and whether the last piece is a stop word.
CASES = {
    "stop": ([(0, BODY), (450, "ストップ")], True),
    "stop without a pause": ([(0, BODY + "ストップ")], True),
    "stop, more, stop": ([(0, BODY), (450, "ストップ"), (210, MORE), (450, "ストップ")], True),
    **{f"stop, {gap} ms, more": ([(0, BODY), (450, "ストップ"), (gap, MORE)], False) for gap in (0, 120, 210, 400, 700)},
    "stop, 0 ms, です": ([(0, BODY), (450, "ストップです")], False),
    "stop, 200 ms, です": ([(0, BODY), (450, "ストップ"), (200, "です")], False),
    "ストップウォッチ": ([(0, "駅前のお店で新しいストップウォッチ")], False),
    "ストップウォッチを": ([(0, "昨日は新しいストップウォッチを買いました")], False),
    "ノンストップ": ([(0, "東京から大阪までノンストップ")], False),
    "音楽をストップ": ([(0, "聞いていた音楽をストップ")], False),
    "サーバー, stop": ([(0, "昨日は新しいサーバー"), (450, "ストップ")], True),
    "音楽を, stop": ([(0, "昨日は新しい音楽を"), (450, "ストップ")], True),
    "「ストップ」という": ([(0, "例えば「ストップ」という言葉があります")], False),
}


def build(pieces, folder, rng):
    samples, starts = room(500 * MS, rng), []
    for pause, text in pieces:
        # Why: cutting at the energy threshold took the unvoiced ス off ストップ, and every row then measured "トップ".
        clip, _, _ = utterance(text, folder)
        samples += room(pause * MS, rng)
        starts.append(len(samples) / MS)
        samples += clip
    return samples + room(3500 * MS, rng), starts[-1], len(samples) / MS


def plain(text):
    return "".join(c for c in text.lower() if c not in "。、「」!！?？ ")


def without_stop(text):
    text = plain(text)
    while any(text.endswith(s) for s in STOPS):
        text = text[:-max(len(s) for s in STOPS if text.endswith(s))]
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--binary", type=Path, default=ROOT / ".build/release/voice-switch")
    parser.add_argument("--audio-dir", type=Path, default=ROOT / ".build/voice-control/audio")
    parser.add_argument("--result-ms", type=int, default=900)
    parser.add_argument("--case", action="append", choices=CASES)
    parser.add_argument("--rep", type=int, default=1)
    args = parser.parse_args()
    args.audio_dir.mkdir(parents=True, exist_ok=True)
    for name in args.case or CASES:
        pieces, stops = CASES[name]
        samples, last, end = build(pieces, args.audio_dir.resolve(), random.Random(name))
        for variant in ("today", "hold"):
            outcomes, wrong, undone, waits, bodies = collections.Counter(), 0, 0, [], []
            for _ in range(args.rep):
                run = listen(args.binary.resolve(), samples, args.result_ms if variant == "hold" else None)
                row = classify(run.stdout, end)
                pasted = [ms for ms, reason in row["cuts"] if reason == "StandaloneStop"]
                # A stop that the last piece itself carries is right; every other one cut the speaker off.
                right = [ms for ms in pasted if stops and ms > last]
                outcomes["stopped" if right else "cut off" if pasted else "kept"] += 1
                wrong += len(pasted) - len(right)
                undone += row["undone"]
                waits += row["paste_wait_ms"]
                heard = [line.split("\t")[3] for line in run.stdout.splitlines() if line.startswith("replay\t") and line.split("\t")[2] == "body"]
                said = "".join(text for _, text in pieces)
                said, got = (without_stop(said), without_stop(heard[-1])) if stops and heard else (plain(said), plain("".join(heard)))
                bodies.append(round(difflib.SequenceMatcher(None, said, got).ratio(), 2))
            ok = not wrong and outcomes["stopped" if stops else "kept"] == args.rep
            print("ok " if ok else "BAD", variant.ljust(5), name, dict(outcomes), "wrong", wrong, "undone", undone, "waits", waits, "body", bodies, flush=True)


if __name__ == "__main__":
    sys.exit(main())
