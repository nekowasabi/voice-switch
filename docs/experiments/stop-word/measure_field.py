"""Count how often the first spoken stop word ended a real recording, from the app log and Superwhisper's saved audio.

python3 docs/experiments/stop-word/measure_field.py --since 2026-12-23T09:08 --out docs/experiments/stop-word/results/field.jsonl
Every recording's last 6 s is cut at 250 ms steps and each cut is heard with 1.5, 3 and 6 s windows (--stop-eval prod).
The last unbroken run of hits starts at the first stop word; a retry extends the run.
  first-try  the recording ended within 1.5 s of that word
  late       it ended later, usually on a retry
  missed     the stop word ends the audio, but silence, a key or the time limit ended the recording (listen to confirm)
  unlocated  ended by the stop word, but no cut finds it
Reads only. Rows hold ids and times, never text.
"""
import argparse
import collections
from datetime import datetime
import json
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from wake_latency_eval import RATE, read_wav, write_wav

MS, STEP, SPAN = RATE // 1000, 250, 6000
LOCATED_GAP = 750  # Hits this close belong to one run: a word said in between breaks it for longer.


def sessions(log, since):
    """{sid: {end, reason, clip, mic}} for every recording that ended after `since`. A stop that later words took back is no end."""
    found = collections.defaultdict(dict)
    for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
        sid = re.search(r"sid=([0-9a-f-]{36})", line)
        if not sid:
            continue
        entry = found[sid[1]]
        try:
            at = datetime.fromisoformat(line.split(" ", 1)[0].replace("Z", "+00:00")).timestamp()
        except ValueError:
            continue
        if reason := re.search(r"dictation session: end reason=(\S+)", line):
            entry.update(end=at, reason=reason[1])
        elif run := re.search(r"(?:superwhisper run|direct recording): started id=(\d+)", line):
            entry["clip"] = run[1]
        elif "dictation taken back" in line:
            entry.clear()
        elif "direct recording: microphone active" in line:
            entry["mic"] = at
    return {sid: e for sid, e in found.items() if e.get("end", 0) >= since}


def judge(reason, hits, last, stop_ms):
    """hits: {cut ms: [end of the stop word in ms]}, last: the final cut, stop_ms: when the recording ended."""
    cuts = sorted(hits, reverse=True)
    if not cuts or cuts[0] < last - 1000:
        return ("unlocated", None) if reason == "StandaloneStop" else ("no stop word", None)
    first = cuts[0]
    for cut in cuts[1:]:
        if first - cut > LOCATED_GAP:
            break
        first = cut
    gap = round(stop_ms - statistics.median(hits[first]))
    if reason != "StandaloneStop":
        return "missed", gap
    return ("first-try" if gap <= 1500 else "late"), gap


def interval(k, n, z=1.96):
    mid, half = (k / n + z * z / 2 / n) / (1 + z * z / n), z * ((k / n * (1 - k / n) + z * z / 4 / n) / n) ** 0.5 / (1 + z * z / n)
    return f"{k}/{n} = {k / n:.1%} (95% {max(0, mid - half):.1%} to {mid + half:.1%})"


def self_check():
    sid, stamp = "0" * 36, "2026-12-24T10:00:0"
    log = [f"{stamp}{second}Z {text} sid={sid}" for second, text in (
        (0, "dictation session: end reason=StandaloneStop"), (1, "superwhisper run: started id=1 after 9 ms"), (2, "dictation taken back:"),
        (5, "dictation session: end reason=Silence"), (6, "superwhisper run: started id=2 after 9 ms"))]
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "log"
        path.write_text("\n".join(log), encoding="utf-8")
        assert [(e["reason"], e["clip"]) for e in sessions(path, 1).values()] == [("Silence", "2")]
        path.write_text("\n".join(log[:3]), encoding="utf-8")
        assert not sessions(path, 1)
    assert judge("StandaloneStop", {4000: [3900], 4250: [3900], 4500: [3900]}, 4500, 4300) == ("first-try", 400)
    assert judge("StandaloneStop", {4000: [3900], 4500: [3900], 6500: [6400], 6000: [3900], 5250: [3900]}, 6500, 6700) == ("late", 2800)
    assert judge("Silence", {}, 4500, 4300)[0] == "no stop word" and judge("Silence", {4500: [4000]}, 4500, 6500)[0] == "missed"


def main():
    self_check()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--since", required=True, type=lambda s: datetime.fromisoformat(s).timestamp(), help="local time")
    parser.add_argument("--log", type=Path, default=Path.home() / "Library/Logs/voice-switch.log")
    parser.add_argument("--recordings", type=Path, default=Path.home() / "Documents/superwhisper/recordings")
    parser.add_argument("--binary", type=Path, default=ROOT / ".build/release/voice-switch")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    found, rows, counts = sessions(args.log, args.since), [], collections.Counter()
    with tempfile.TemporaryDirectory() as folder:
        manifest, results, clips = Path(folder) / "cuts.jsonl", Path(folder) / "out.jsonl", {}
        with manifest.open("w") as out:
            for sid, entry in found.items():
                source = args.recordings / entry.get("clip", "-") / "output.ogg"
                if not source.exists():
                    counts["no audio, " + entry["reason"]] += 1
                    continue
                wav = Path(folder) / f"{sid}.wav"
                subprocess.run(["ffmpeg", "-v", "error", "-i", str(source), "-ar", str(RATE), "-ac", "1", str(wav)], check=True)
                audio = read_wav(str(wav))
                length = len(audio) // MS
                clips[sid] = length
                for cut in range(length, max(700, length - SPAN), -STEP):
                    path = Path(folder) / f"{sid}_{cut}.wav"
                    write_wav(str(path), audio[max(0, cut - 6000) * MS:cut * MS])
                    for window in (1.5, 3, 6):
                        out.write(json.dumps(dict(id=f"{sid}_{cut}", path=str(path), split="field", category="stop", window_sec=window)) + "\n")
        subprocess.run([str(args.binary), "--stop-eval", str(manifest), "--modes", "prod", "--out", str(results)], check=True, capture_output=True)
        hits, failed = collections.defaultdict(lambda: collections.defaultdict(list)), 0
        for line in results.read_text(encoding="utf-8").splitlines():
            row = json.loads(line)
            failed += row["recognizer_failed"]
            if row["raw_detected"] and row.get("end_ms") is not None:
                sid, cut = row["id"].rsplit("_", 1)
                hits[sid][int(cut)].append(int(cut) - row["window_ms"] + row["end_ms"])
    for sid, length in clips.items():
        entry = found[sid]
        stop_ms = (entry["end"] - entry["mic"]) * 1000 if "mic" in entry else length
        verdict, gap = judge(entry["reason"], hits[sid], length, stop_ms)
        counts[verdict] += 1
        rows.append(dict(clip=entry["clip"], ended=datetime.fromtimestamp(entry["end"]).isoformat(timespec="seconds"),
                         reason=entry["reason"], verdict=verdict, after_word_ms=gap))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
    bad, all_said = counts["late"] + counts["missed"], counts["first-try"] + counts["late"] + counts["missed"]
    print(dict(counts), "recognizer failures", failed)
    if all_said:
        print("first stop word did not end the recording:", interval(bad, all_said))


if __name__ == "__main__":
    main()
