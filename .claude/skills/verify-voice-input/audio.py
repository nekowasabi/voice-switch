#!/usr/bin/env python3
"""Compare the same synthetic waveforms with the default and whisperMode settings."""
import json
import math
import os
from pathlib import Path
import random
import statistics
import subprocess
import sys
import zlib

sys.path.insert(0, "scripts")
from wake_latency_eval import PROSODY, RATE, VERDICT, say, write_wav

levels = {"quiet": (.001, .00005), "office": (.002, .0004), "lower": (.0005, .00004),
          "normal": (.05, .001), "noisy": (.007, .002)}
phrases = {"w": "音声入力", "b": "音声入力、明日の予定を教えて", "n": "音声認識の精度を上げたい", "s": "入力ストップ"}
out = Path(sys.argv[1])
out.mkdir()
cases = {}
for pid, rate, pitch in PROSODY:
    for kind, text in phrases.items():
        samples = say(text, rate, pitch, str(out / "speech"))
        rms = math.sqrt(statistics.mean(v * v for v in samples))
        for level, (voice, noise) in levels.items():
            name = f"{pid}-{kind}-{level}"
            path = str(out / f"{name}.wav")
            rng = random.Random(zlib.crc32(name.encode()))
            wave = [0] * RATE + samples + [0] * RATE
            write_wav(path, [max(-32768, min(32767, round(32768 * (v * voice / rms + rng.gauss(0, noise)))))
                             for v in wave])
            cases[path] = (level, kind)
for noise in [.0002, .0004, .0006, .0008, .001, .0015, .002, .003]:
    path = str(out / f"pn-n-noise{noise}.wav")
    rng = random.Random(123)
    write_wav(path, [round(rng.gauss(0, noise * 32768)) for _ in range(5 * RATE)])
    cases[path] = ("noise", "n")


def drive(mode):
    config = json.loads(Path("config.example.json").read_text())
    if mode == "on":
        config["whisperMode"] = True
    cfg = out / f"{mode}.json"
    cfg.write_text(json.dumps(config))
    run = subprocess.run([".build/release/voice-switch", "--check", *cases], text=True, capture_output=True,
                         env=dict(os.environ, VOICE_SWITCH_CONFIG=str(cfg)), timeout=600)
    (out / f"{mode}.out").write_text(run.stdout)
    (out / f"{mode}.err").write_text(run.stderr)
    if run.returncode:
        sys.exit(f"FAIL {mode} --check ({run.returncode}) {run.stdout[:300]} {run.stderr[:300]}")
    rows = dict(line.split("\t", 1) for line in run.stdout.splitlines() if "\t" in line)
    if rows.keys() != cases.keys() or run.stderr.count("whisper=<unavailable>") != len(cases):
        sys.exit(f"FAIL {mode} incomplete results or second recognizer active")
    hits = {}
    for path, (level, kind) in cases.items():
        words = json.loads(rows[path])
        woke = any(VERDICT.match(w) for w in words)
        stop = "入力ストップ" in words
        body = any("dictate@" in w and "明日" in w and "予定" in w for w in words)
        if (woke and kind in "ns") or (stop and kind != "s") or (level == "noise" and words):
            sys.exit(f"FAIL {mode} false activation {Path(path).name}")
        if kind != "n":
            key = (level, kind)
            hits[key] = hits.get(key, 0) + int({"w": woke, "b": body, "s": stop}[kind])
    print(mode, hits, flush=True)
    return hits


base = drive("off")
enabled = drive("on")
for (level, kind), before in base.items():
    after = enabled[level, kind]
    if after < before or (level in ("quiet", "office", "lower") and after == before):
        sys.exit(f"FAIL {level} {kind} {before} -> {after}")
print("PASS --check", len(cases))
