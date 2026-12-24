#!/usr/bin/env python3
"""Check stop-word deadlines without treating an AppKit draw as physical presentation."""
import argparse
import json
from math import comb
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TESTS = ROOT / "tests/voice-control"
BIN = ROOT / ".build/release/voice-switch"
sys.path.insert(0, str(TESTS))
import check
import score

POSITIVE = ("separate", "inline", "stop-alone", "overlap")
NEGATIVE = ("quoted", "pause", "video-stop")


def doctor():
    missing = [cmd for cmd in ("everystate", "say", "afconvert", "swiftc") if not shutil.which(cmd)]
    if "say" not in missing and "Kyoko" not in subprocess.check_output(["say", "-v", "?"], text=True):
        missing.append("Kyoko")
    if not BIN.is_file() or any(p.stat().st_mtime > BIN.stat().st_mtime
                                for p in [ROOT / "Package.swift", *ROOT.glob("Sources/**/*.swift")]):
        missing.append("swift build -c release --product voice-switch")
    if missing:
        sys.exit("Missing or stale: " + ", ".join(missing))
    subprocess.run([BIN, "--vad-selftest"], check=True)
    print("READY", BIN)


def models():
    for model in ("StopDeadline", "StopRecovery", "StopHold", "HoldSilence"):
        for name, fault in check.CONFIGS[model].items():
            check.check(HERE / (model + ".tla"), HERE / (name + ".cfg"), fault)
    for model in ("Trigger", "TargetDelivery", "TargetPreparation", "SessionHandoff"):
        check.check(TESTS / (model + ".tla"), TESTS / (model + ".cfg"))
    subprocess.run(["sh", "tests/macos/StopWord/run.sh"], cwd=ROOT, check=True)


def timely(row, clock):
    start, end, visible = (row.get(key) for key in ("anchor_ms", "confirmed_ms", clock))
    return (row["correct"] is True and None not in (start, end, visible)
            and start <= end <= visible <= start + 100)


def replay(path, rows):
    with tempfile.TemporaryDirectory() as tmp:
        check.replay(Path(tmp), path)
    cases = POSITIVE + NEGATIVE
    if len(rows) != 2 * len(cases):
        raise ValueError("expected one wake and one outcome per case")
    passed = True
    for case in cases:
        wake, result = [r for r in rows if r["context"] == case]
        stop = case in POSITIVE
        cuts = ["StandaloneStop"] if stop else ["Silence"]
        if case == "stop-alone":
            cuts = []
        body_ok = result["body"] == result["expected_body"]
        ok = (wake["kind"] == "wake" and wake["correct"] and wake["cuts"] == cuts
              and result["kind"] == ("stop" if stop else "none") and result["correct"]
              and body_ok)
        print(case, "wake=", wake["correct"], "outcome=", result["correct"],
              "body_ok=", body_ok, "cuts=", wake["cuts"])
        if stop:
            for key in ("preview_draw_ms", "confirmed_ms", "draw_ms"):
                t = result.get(key)
                print(" ", key, None if t is None else round(t - result["anchor_ms"], 3))
            ok = ok and timely(result, "draw_ms")
        passed = passed and ok
    print("Replay only. Physical HUD and probability unverified.")
    return passed


def supported(n, hits):
    # One-sided exact binomial test at p=0.99, alpha=0.05.
    return (n > 0 and hits * 100 >= 99 * n
            and 20 * sum(comb(n, k) * 99**k for k in range(hits, n + 1)) <= 100**n)


def device(rows):
    stops = [r for r in rows if r["kind"] == "stop"]
    negatives = [r for r in rows if r["kind"] == "none"]
    if not stops or not negatives or len(stops) + len(negatives) != len(rows):
        raise ValueError("expected both stop and none trials")
    hits = sum(r["correct"] is True for r in stops)
    fast = sum(timely(r, "painted_ms") for r in stops)
    safe = (all(r["correct"] is True and r.get("exposure_ms") and r.get("sends") == 0 for r in negatives)
            and all(r.get("false_wakes") == r.get("false_stops") == 0
                    and r.get("expected_sends") == r.get("sends") in (0, 1)
                    and r.get("expected_body") is not None and r["expected_body"] == r.get("body")
                    for r in rows))
    print("n=", len(stops), "stops=", hits, "within_100ms=", fast, "safe=", safe)
    return (safe and all(r["correct"] is not None for r in stops)
            and hits == fast and supported(len(stops), hits))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["doctor", "models", "replay", "device"])
    parser.add_argument("path", type=Path, nargs="?")
    args = parser.parse_args()
    if args.mode == "doctor":
        doctor()
    elif args.mode == "models":
        models()
    else:
        if not args.path:
            parser.error("expected trials.jsonl")
        data = [json.loads(line) for line in args.path.read_text().splitlines()]
        score.evaluate(data)
        if any(r["source"] != args.mode or r.get("variant", "candidate") != "candidate" for r in data):
            parser.error("mixed sources or variants")
        success = replay(args.path, data) if args.mode == "replay" else device(data)
        sys.exit(0 if success else 1)
