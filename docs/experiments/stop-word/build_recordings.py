"""Make data/recordings.jsonl, the clips replay_recordings.py plays, from Superwhisper's saved recordings on this Mac.

python3 docs/experiments/stop-word/build_recordings.py --since 2026-12-18
A clip is "stop" when Superwhisper's own transcript ends with a stop word, else "none", and "noise" when it heard no words.
stop_end_ms is where the first of the closing stop words ends by Superwhisper's timestamps, so a retry does not move it.
"live" is how the app ended that recording (app log): stopped, silence, missed (a stop word that did not stop it) or unknown.
Copies audio into the git-ignored data/ folder. The manifest never holds the recognized text.
"""
import argparse
import collections
from datetime import datetime
import json
from pathlib import Path
import re
import subprocess
import sys

from measure_field import sessions
from replay_recordings import HERE, MAX_SECONDS, RATE, STOPS

IGNORED = re.compile(r"[\s、。,.!?！？「」]")


def first_stop_end(segments):
    """End in ms of the first stop word in the unbroken run of stop words that closes the transcript, or None."""
    text, ends = "", []  # ends[i]: when the token that wrote text[i] ended
    for segment in segments:
        part = IGNORED.sub("", segment["text"]).lower()
        text += part
        ends += [segment["end"]] * len(part)
    found = None
    while word := next((s for s in sorted(STOPS, key=len, reverse=True) if text.endswith(s)), None):
        found = round(ends[len(text) - 1] * 1000)
        text = text[:-len(word)]
    return found


def main():
    say = [dict(text=t, end=e) for t, e in (("行きます", 1.0), ("。", 1.1), ("スト", 1.5), ("ップ", 1.8), ("ストップ。", 4.0))]
    assert first_stop_end(say) == 1800 and first_stop_end(say[:4]) == 1800 and first_stop_end(say[:2]) is None
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--since", required=True, type=lambda s: datetime.fromisoformat(s).timestamp(), help="local time")
    parser.add_argument("--log", type=Path, default=Path.home() / "Library/Logs/voice-switch.log")
    parser.add_argument("--recordings", type=Path, default=Path.home() / "Documents/superwhisper/recordings")
    parser.add_argument("--out", type=Path, default=HERE / "data/recordings.jsonl")
    args = parser.parse_args()
    ended = {e["clip"]: e["reason"] for e in sessions(args.log, args.since).values() if "clip" in e}
    wavs = args.out.parent / "recordings"
    wavs.mkdir(parents=True, exist_ok=True)
    rows, counts = [], collections.Counter()
    for folder in sorted(args.recordings.iterdir()):
        source, meta = folder / "output.ogg", folder / "meta.json"
        if not folder.name.isdigit() or int(folder.name) < args.since or not (source.exists() and meta.exists()):
            continue
        said = json.loads(meta.read_text(encoding="utf-8"))
        if (said.get("duration") or 0) > MAX_SECONDS * 1000:
            counts["too long"] += 1
            continue
        end = first_stop_end(said.get("segments") or [])
        label = "stop" if end is not None else "none" if (said.get("rawResult") or "").strip() else "noise"
        reason = ended.get(folder.name)
        live = "unknown" if reason is None else "stopped" if reason == "StandaloneStop" else "missed" if label == "stop" else "silence"
        wav = wavs / f"{folder.name}.wav"
        if not wav.exists():
            subprocess.run(["ffmpeg", "-v", "error", "-i", str(source), "-ar", str(RATE), "-ac", "1", str(wav)], check=True)
        rows.append(dict(id=folder.name, path=str(wav.relative_to(args.out.parent)), label=label, live=live, stop_end_ms=end))
        counts[f"{label}, {live}"] += 1
    args.out.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
    print(dict(counts))


if __name__ == "__main__":
    sys.exit(main())
