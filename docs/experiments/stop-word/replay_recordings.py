"""Replay saved recordings through the real macOS listener and count how each one ends. JSONL on stdout.

python3 docs/experiments/stop-word/replay_recordings.py --rep 3 > docs/experiments/stop-word/results/replay.jsonl
python3 docs/experiments/stop-word/replay_recordings.py --summary docs/experiments/stop-word/results/replay.jsonl
Reads data/recordings.jsonl (build_recordings.py): {"id", "path", "label": "stop"|"none"|"noise", "live": "stopped"|"missed"|
"silence"|"unknown", "stop_end_ms"}. --manifest data/recorded.jsonl plays the prompts of record_dataset.py instead.
stop_end_ms is where the first stop word ends (null: no stop word). A clip can also hold the retries, about 2 s later, so
"stop" means the recording ended within 1.5 s of the first one and "late" means it took a retry.
Each clip gets quiet room noise before and after it. The bump condition adds one 180 ms noise after the first stop word.
The hold variant turns on the undoable stop (StopHold) and feeds it a stand-in transcription result --result-ms after each
stop. There a stop counts once its paste is decided, "undone" counts the stops that later words took back, and
paste_wait_ms is what the decision added after the result.
--setting replays the hold variant with one number changed; --changed then counts the clips whose result differs from "base".
"again" changes nothing, so it shows how much two runs of the same setting differ.
The listener runs in an isolated HOME: no microphone, no Superwhisper, no paste. The recording HUD does appear.
Rows never hold the recognized text.
"""
import argparse
import collections
from concurrent.futures import ThreadPoolExecutor
import json
import os
import random
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path[:0] = [str(ROOT / "tests/voice-control"), str(ROOT / "scripts")]
from replay import WHISPER
from wake_latency_eval import FRAME, RATE, read_wav, write_wav

STOPS = ["ed", "入力ストップ", "ストップ"]
MS = RATE // 1000
LEAD, TAIL = 500 * MS, 1500 * MS
MAX_SECONDS = 32  # --simulate gives up after 40 s, and it appends 5 s of silence itself.
CONFIG = {
    "locale": "ja_JP", "wakeWords": ["音声入力"], "stopWords": STOPS, "command": "", "whisperMode": True,
    "maxSeconds": 2.5, "hangoverMs": 300, "prerollMs": 300, "minSpeechMs": 300, "vadRatio": 3.0, "vadMinRMS": 0.005,
    "dictation": {"echoCancellation": False, "maxSeconds": 60, "startTimeoutMs": 3000, "superwhisperMode": "replay",
                  "noWakeWord": {"autoIdle": True, "endSilenceMs": 2500, "minHandoffMs": 1000}},
}


# What --setting changes: the time to the stand-in result, the windows a stop word is listened for in, the voice threshold.
SETTINGS = {
    "base": {}, "again": {}, "result 1500 ms": {"result_ms": 1500}, "result 3000 ms": {"result_ms": 3000},
    "windows 3,6 s": {"windows": "3,6"}, "windows 2,4 s": {"windows": "2,4"},
    "threshold half": {"threshold": 0.5}, "threshold double": {"threshold": 2},
}


def rms(frame):
    return (sum(s * s for s in frame) / max(1, len(frame))) ** 0.5


def room(count, rng):
    levels = (21, 36, 59, 29)  # The room tone of replay.py's auto-room-stop.
    return [rng.choice((-1, 1)) * levels[i // FRAME % 4] for i in range(count)]


def last_sound(clip):
    levels = [rms(clip[i:i + FRAME]) for i in range(0, len(clip) - FRAME + 1, FRAME)]
    loud = sorted(levels)[int(len(levels) * 0.95)]
    return (max(i for i, level in enumerate(levels) if level > loud * 0.1) + 1) * FRAME


def build(clip, end_ms, condition, rng):
    """The samples to feed and the time in ms at which the first stop word ends, or the last sound when there is none."""
    end = last_sound(clip) if end_ms is None else end_ms * MS
    samples = room(LEAD, rng) + clip + room(TAIL, rng)
    if condition == "bump":
        at, count = LEAD + end + 200 * MS, 180 * MS
        level = rms(clip[max(0, end - 300 * MS):end]) / 2
        for i in range(count):
            samples[at + i] = max(-32768, min(32767, samples[at + i] + round(rng.gauss(0, level) * (1 - i / count))))
    return samples, (LEAD + end) / MS


def ends_with_stop(text):
    return text.rstrip("。、.!！ ").lower().endswith(("ストップ", "ed"))


def classify(output, end):
    start, cuts, opened, errors, heard, drained = None, [], 0, 0, False, False
    holds, result, undone, waits, listenings, recognitions, stop_in_text = [], 0, 0, [], 0, 0, None
    for line in output.splitlines():
        if not line.startswith("replay\t"):
            continue
        _, clock, event, *args = line.split("\t")
        if event == "begin":
            start = int(clock)
        elif event == "auto-open":
            opened += 1
        elif event == "recognition-error":
            errors += 1
        elif event == "recognition" and args:
            recognitions += 1
            heard = heard or ends_with_stop(args[0])
        elif event == "cut":
            cuts.append((round((int(clock) - start) / 1e6), args[0]))
        elif event == "listened":
            listenings += 1
        elif event == "hold":
            holds.append(round((int(clock) - start) / 1e6))
        elif event == "result":
            result = int(clock)
        elif event == "verdict" and args[0] == "paste":
            cuts.append((holds.pop(0), "StandaloneStop"))  # A retry can stop again before the first result comes.
            waits.append(round((int(clock) - result) / 1e6))
        elif event == "verdict":
            holds.pop(0)
            undone += 1
        elif event == "body":
            stop_in_text = ends_with_stop(args[0])
        elif event == "drained":
            drained = True
    stops = [ms for ms, reason in cuts if reason == "StandaloneStop"]
    final = [c for c in cuts if c[0] >= end - 300]
    if not opened:
        outcome = "unopened"
    elif not final:
        outcome = "open"
    elif final[0][1] != "StandaloneStop":
        outcome = "silence"
    else:
        outcome = "stop" if final[0][0] <= end + 1500 else "late"
    return dict(outcome=outcome, after_word_ms=round(final[0][0] - end) if final else None, heard_stop=heard,
                early_stops=sum(ms < end - 300 for ms in stops), stops=len(stops), opened=opened,
                recognition_errors=errors, cuts=cuts, drained=drained, undone=undone, paste_wait_ms=waits,
                listenings=listenings, recognitions=recognitions, stop_in_text=stop_in_text)


def listen(binary, samples, result_ms=None, windows=None, threshold=1):
    with tempfile.TemporaryDirectory() as home:
        home = os.path.realpath(home)
        wav, config, model = Path(home) / "clip.wav", Path(home) / "config.json", Path(home) / WHISPER
        write_wav(str(wav), samples)
        scaled = {key: CONFIG[key] * threshold for key in ("vadRatio", "vadMinRMS")}
        config.write_text(json.dumps({**CONFIG, **scaled}), encoding="utf-8")
        # The word check runs speech.cpp like the real app, which takes 0.1 s; its fallback, Whisper, took 1 s here.
        for link in (model, Path(home) / ".local/bin/speech", Path(home) / "Library/Caches/speech.cpp"):
            link.parent.mkdir(parents=True, exist_ok=True)
            link.symlink_to(Path.home() / link.relative_to(home))
        env = dict(PATH="/usr/bin:/bin", HOME=home, CFFIXED_USER_HOME=home, VOICE_SWITCH_CONFIG=str(config),
                   VOICE_SWITCH_DISABLE_SPEECH_CPP="0", SIMULATE_CHUNK_MS="100")
        if result_ms is not None:
            env["VOICE_SWITCH_STOP_HOLD_MS"] = str(result_ms)
        if windows:
            env["VOICE_SWITCH_STOP_HOLD_WINDOWS"] = windows
        return subprocess.run([str(binary), "--simulate", str(wav), "replay"], text=True, capture_output=True, timeout=60, env=env)


def summary(path):
    rows = [json.loads(line) for line in Path(path).read_text(encoding="utf-8").splitlines()]
    groups = collections.defaultdict(list)
    for row in rows:
        groups[(row["label"], row["live"], row["condition"], row.get("variant", "today"))].append(row)
    for key, group in sorted(groups.items()):
        clips = collections.defaultdict(list)
        for row in group:
            clips[row["id"]].append(row["outcome"] == "stop")
        delays = sorted(r["after_word_ms"] for r in group if r["outcome"] == "stop")
        print(*key, "runs", len(group), dict(collections.Counter(r["outcome"] for r in group)),
              "| clips", len(clips), "always", sum(all(c) for c in clips.values()), "never", sum(not any(c) for c in clips.values()),
              "| early stops", sum(r.get("early_stops", 0) for r in group),
              "| not stopped though heard", sum(r["outcome"] in ("late", "silence", "open") and r["heard_stop"] for r in group),
              "| undone", sum(r.get("undone", 0) for r in group), "| longest paste wait ms", max((w for r in group for w in r.get("paste_wait_ms", [])), default=None),
              "| stop ms median", delays[len(delays) // 2] if delays else None)


def changed(rows):
    """{setting: (clips whose result differs from base, clips compared)}. The result is whether a stop word ended the clip."""
    ended = collections.defaultdict(dict)
    for row in rows:
        if row["outcome"] in ("stop", "late", "silence", "open"):
            ended[row["setting"]][row["id"]] = row["outcome"] in ("stop", "late")
    base = ended.pop("base")
    return {name: (sum(clips[i] != base[i] for i in clips if i in base), sum(i in base for i in clips)) for name, clips in ended.items()}


def self_check():
    def log(*events):
        return "\n".join(f"replay\t{int(ms * 1e6)}\t{event}" for ms, event in events)
    stop = classify(log((0, "begin\t3"), (600, "auto-open"), (2000, "recognition\tはいストップ"), (2200, "cut\tStandaloneStop")), 2000)
    assert (stop["outcome"], stop["after_word_ms"], stop["early_stops"]) == ("stop", 200, 0), stop
    miss = classify(log((0, "begin\t3"), (600, "auto-open"), (900, "cut\tStandaloneStop"), (4500, "cut\tSilence")), 2000)
    assert (miss["outcome"], miss["early_stops"], miss["heard_stop"]) == ("silence", 1, False), miss
    retry = classify(log((0, "begin\t3"), (600, "auto-open"), (4300, "cut\tStandaloneStop")), 2000)
    assert retry["outcome"] == "late", retry
    assert classify(log((0, "begin\t3")), 2000)["outcome"] == "unopened"
    row = dict(id=1, outcome="stop", setting="base")
    assert changed([row, {**row, "id": 2}, {**row, "setting": "again"}, {**row, "id": 2, "setting": "again", "outcome": "silence"}]) == {"again": (1, 2)}
    undone = classify(log((0, "begin\t3"), (600, "auto-open"), (900, "hold"), (1800, "result"), (1800, "verdict\tdiscard"),
                          (2200, "hold"), (3100, "result"), (3150, "verdict\tpaste")), 2000)
    assert (undone["outcome"], undone["after_word_ms"], undone["early_stops"], undone["undone"], undone["paste_wait_ms"]) == ("stop", 200, 0, 1, [50]), undone


def trial(args, rep, item, condition, variant, setting):
    clip = read_wav(str(args.manifest.parent / item["path"]))
    row = dict(id=item["id"], label=item["label"], live=item["live"], condition=condition, variant=variant, setting=setting, rep=rep,
               load=round(os.getloadavg()[0], 1))
    if len(clip) > MAX_SECONDS * RATE:
        return {**row, "outcome": "too-long"}
    samples, end = build(clip, item["stop_end_ms"], condition, random.Random(f"{item['id']}{condition}"))
    try:
        run = listen(args.binary.resolve(), samples, **({"result_ms": args.result_ms, **SETTINGS[setting]} if variant == "hold" else {}))
    except subprocess.TimeoutExpired:
        return {**row, "outcome": "error", "error": "timeout"}
    row.update(classify(run.stdout, end), end_ms=round(end))
    if run.returncode:  # A crash after the input drained is a teardown fault, not a lost result.
        row.update(error=f"exit {run.returncode}", **({} if row["drained"] else {"outcome": "error"}))
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--binary", type=Path, default=ROOT / ".build/release/voice-switch")
    parser.add_argument("--manifest", type=Path, default=HERE / "data/recordings.jsonl")
    parser.add_argument("--label", choices=("stop", "none", "noise"), default="stop")
    parser.add_argument("--condition", action="append", choices=("plain", "bump"))
    parser.add_argument("--variant", action="append", choices=("today", "hold"))
    parser.add_argument("--setting", action="append", choices=SETTINGS, help="hold variant only")
    parser.add_argument("--result-ms", type=int, default=900)
    parser.add_argument("--rep", type=int, default=1)
    parser.add_argument("--limit", type=int, help="a fixed random choice of this many clips")
    parser.add_argument("--jobs", type=int, default=1, help="runs at once; more than 1 slows recognition down")
    parser.add_argument("--summary", metavar="ROWS")
    parser.add_argument("--changed", metavar="ROWS")
    args = parser.parse_args()
    self_check()
    if args.summary:
        return summary(args.summary)
    if args.changed:
        for name, (differ, clips) in changed([json.loads(line) for line in Path(args.changed).read_text(encoding="utf-8").splitlines()]).items():
            print(f"{name}: {differ}/{clips} = {differ / clips:.1%}")
        return None
    items = [json.loads(line) for line in args.manifest.read_text(encoding="utf-8").splitlines()]
    items = [{"label": "none" if i["category"].startswith("hard_neg") else "stop", "live": i["category"], "stop_end_ms": None, **i}
             if "category" in i else i for i in items]
    items = [i for i in items if i["label"] == args.label]
    if args.limit:
        items = random.Random(0).sample(items, min(args.limit, len(items)))
    trials = [(rep, item, condition, variant, setting) for rep in range(args.rep) for item in items
              for condition in args.condition or ("plain", "bump") for variant in args.variant or ("today",)
              for setting in (args.setting if variant == "hold" and args.setting else ("base",))]
    with ThreadPoolExecutor(args.jobs) as pool:
        for row in pool.map(lambda t: trial(args, *t), trials):
            print(json.dumps(row, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    sys.exit(main())
