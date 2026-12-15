"""Replay synthetic Japanese cues through the macOS listener. JSONL on stdout.

python3 tests/voice-control/replay.py --case separate --rep 1 > trials.jsonl
Use the same --audio-dir across runs. Baseline needs the same replay instrumentation.
The automatic cases use the installed local Whisper model. No microphone or delivery runs.
The anchor is the scheduled end of the last 30 ms frame with RMS > 0.005 in
the isolated cue. audio_ms is consumed audio, all other times use feed start.
draw_ms is AppKit drawing completion. Physical presentation is unobserved.
Early full wake matches retain their state result but no latency sample.
Exit status reports collection failures. Evaluate the rows for recognition quality.
"""
import argparse
import hashlib
import json
import os
import random
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from wake_latency_eval import FRAME, RATE, read_wav, say, segments, write_wav

WAKE, BODY, STOP = "音声入力", "今日は晴れです", "入力ストップ"
# Wake, pause, body, pause, stop. Zero pauses join separately rendered clips.
CASES = {
    "separate": (WAKE, 600, BODY, 450, STOP),
    "inline": (WAKE, 0, BODY, 0, STOP),
    "prefix": ("音声", 0, "", 0, ""),
    "alone": (WAKE, 0, "", 0, ""),
    "natural": (WAKE, 0, "", 0, ""),
    "stop-alone": (WAKE, 0, "", 600, STOP),
    "quoted": (WAKE, 600, STOP + "という言葉を消して", 0, ""),
    "pause": (WAKE, 600, STOP + "[[slnc 120]]という言葉を消して", 0, ""),
    "near": ("", 0, "音声認識の精度を上げたい", 0, ""),
    "topic": ("", 0, "音声入力の設定を開く", 0, ""),
    "video": ("", 0, "", 0, ""),
    "video-gap": ("", 0, "", 0, ""),
    "video-stop": (WAKE, 600, BODY + "明日も晴れです", 0, ""),
    "overlap": (WAKE, 600, BODY, 450, STOP),
    "auto": ("", 0, BODY, 0, ""),
    "auto-wake": (WAKE, 600, BODY, 450, STOP),
    "auto-video": ("", 0, "", 0, ""),
    "auto-gap": ("", 0, "", 0, ""),
    "auto-room": ("", 0, "", 0, ""),
    "auto-clicks": ("", 0, "", 0, ""),
    "fan-stop": (WAKE, 600, "今日は天気がいいので公園まで散歩に行きます", 450, STOP),
    "auto-click-stop": ("", 0, "今日は天気がいいので公園まで散歩に行きます", 450, STOP),
    "auto-room-stop": ("", 0, "今日は天気がいいので公園まで散歩に行きます", 450, "ストップ"),
}
WITH_PLAYBACK = {"video", "video-gap", "video-stop", "auto-video", "auto-gap", "auto-room", "overlap"}
WHISPER = Path("Library/Application Support/voice-switch/models/ggml-large-v3-turbo-q5_0.bin")
CONFIG = {"wakeWords": [WAKE, "音声"], "stopWords": [STOP], "earlyWakeMs": 300,
          "command": "", "dictation": {"echoCancellation": False}}


def utterance(text, folder, speed=None, pitch=""):
    key = f"{speed}:{pitch}:{text}" if speed or pitch else text
    path = folder / (hashlib.sha256(key.encode()).hexdigest() + ".wav")
    if not path.exists():
        write_wav(str(path), say(text, speed, pitch, str(Path.home() / "render")))
    clip = read_wav(str(path))
    voiced = segments(clip)
    if not voiced:
        raise ValueError(f"{path}: no synthetic speech")
    start, end = voiced[0][0], voiced[-1][1]
    return clip, start * RATE // 1000, end * RATE // 1000


def cached(path, samples):
    if not path.exists():
        write_wav(str(path), samples)
    if read_wav(str(path)) != samples:
        raise ValueError(f"{path}: cached audio differs; use a fresh --audio-dir")
    return path


def video_stop(folder):
    """A video speaks the stop word between two phrases while the reference drops out for 780 ms."""
    def clip(text, speed=None, pitch=""):
        audio, first, last = utterance(text, folder, speed, pitch)
        return audio[first:last]

    ms = RATE // 1000
    wake = [0] * (RATE // 2) + clip(WAKE)
    start = wake + [0] * (600 * ms) + clip(BODY) + [0] * (270 * ms)
    stop = clip(STOP, 222, "[[pbas 50]]")
    near = start + [0] * (len(stop) + 450 * ms) + clip("明日も晴れです", 185) + [0] * RATE
    lead = clip("次のニュースに進みます", 222, "[[pbas 50]]")
    tail = clip("明日の予定です", 222, "[[pbas 50]]")
    at = len(start)
    far = (lead * (1 + at // len(lead)))[:at - 105 * ms] + [0] * (105 * ms) + stop + [0] * (200 * ms) + tail * 2
    length = max(len(near), len(far) + 5300)
    near.extend([0] * (length - len(near)))
    far.extend([0] * (length - len(far)))
    delayed = [0] * (2610 + 705) + far
    noise = random.Random(8862351)
    samples = []
    for i, local in enumerate(near):
        # Direct sound at 163 ms and two reflections 22 and 44 ms later.
        j = i + 705
        echo = delayed[j] + 0.3 * delayed[j - 3] - 0.18 * delayed[j - 7] + 0.1 * delayed[j - 50]
        echo += 1.6 * (0.24 * delayed[j - 352] - 0.17 * delayed[j - 705])
        samples.append(max(-32768, min(32767, round(0.8 * local + 0.2 * echo + noise.gauss(0, 3)))))
    far[at:at + 780 * ms] = [0] * (780 * ms)
    return (cached(folder / "video-stop.wav", samples), cached(folder / "video-stop-ref.wav", far),
            {"wake": len(wake) * 1000 / RATE}, length * 1000 / RATE)


def fixture(case, folder):
    if case == "video-stop":
        return video_stop(folder)
    wake, before, body, after, stop = CASES[case]
    samples, anchors = [0] * (RATE // 2), {}
    if case == "auto":
        anchors["auto"] = len(samples) * 1000 / RATE
    if case == "auto-clicks":
        for gap in (250, 80, 110, 40, 70, 220, 550):
            samples.extend([10000, -7500, 4000, -1000] + [0] * (gap * RATE // 1000))
    for role, pause, text in (("wake", 0, wake), ("body", before, body), ("stop", after, stop)):
        if not text:
            continue
        clip, start, end = utterance(text, folder)
        samples += [0] * (pause * RATE // 1000)
        if case == "natural":
            anchors[role] = (len(samples) + end) * 1000 / RATE
            samples += clip
        else:
            samples += clip[start:end]
            anchors[role] = len(samples) * 1000 / RATE
    # Keep the acoustic anchor on the clean cue, before adding interference.
    if case == "fan-stop":
        rng = random.Random(16)
        samples.extend(rng.randint(-350, 350) for _ in range(2 * RATE))
    if case == "auto-click-stop":
        samples.extend([0] * (90 * RATE // 1000) + [800] * (4 * RATE // 1000))
    if case == "auto-room-stop":
        rng = random.Random(17)
        # Vary RMS on the listener's 30 ms boundaries, even when the cue ends mid-frame.
        start = len(samples)
        levels = (21, 36, 59, 29)
        samples.extend(rng.choice((-1, 1)) * levels[i // FRAME % len(levels)]
                       for i in range(start, start + 2 * RATE))
    reference = None
    if case in WITH_PLAYBACK:
        reference = folder / "playback.wav"
        if not reference.exists():
            text = "音声入力。ニュースを読みます。入力ストップ。音声入力。明日の予定です。"
            playback = say(text, 190, "[[pbas 44]]", str(Path.home() / "playback"))
            write_wav(str(reference), playback)
        playback = read_wav(str(reference))
        if not segments(playback):
            raise ValueError("empty playback source")
        delay = RATE // 10
        if case in ("auto-gap", "video-gap"):
            clip, start, end = utterance(WAKE, folder)
            at = RATE * 24 // 10
            playback = playback[:at] + clip[start:end] + playback[RATE:RATE + RATE // 2]
            # Only the reference drops out. The simulated speaker keeps playing the wake word.
            reference = cached(folder / "reference-gap.wav",
                               playback[:at] + [0] * (RATE * 3 // 4) + playback[at + RATE * 3 // 4:])
        samples += [0] * max(0, len(playback) + delay - len(samples))
        paths = [(2, 0.4), (5, -0.22), (63, 0.13)] if case in ("auto-gap", "video-gap", "auto-room") else []
        if case == "auto-room":
            paths += [(271, 0.58), (659, 0.36)]
        gain = 0.42 if case == "auto-room" else 0.2
        for i, sample in enumerate(playback):
            reflected = sum(playback[i - lag] * factor for lag, factor in paths if i >= lag)
            echo = (sample + reflected) * gain
            samples[i + delay] = min(32767, max(-32768, samples[i + delay] + round(echo)))
    wav = cached(folder / (case + ".wav"), samples)
    return wav, reference, anchors, len(samples) * 1000 / RATE


def grade(case, anchors, duration, output):
    wake, _, body, _, stop = CASES[case]
    captures = []
    phases, heard, errors, cuts = [], [], 0, []
    showing = start = transcript = loaded = None
    active = suppressed = rejected = 0
    complete = drained = False
    for line in output.splitlines():
        if not line.startswith("replay\t"):
            continue
        _, clock, event, *args = line.split("\t")
        if event == "input":
            loaded = int(args[0])
            continue
        if event == "begin":
            start = int(clock)
            continue
        if start is None:
            continue
        ms = round((int(clock) - start) / 1e6, 3)
        if event == "phase":
            phases.append(dict(phase=args[0], decision_ms=ms, audio_ms=int(args[1]), draw_ms=None))
        elif event == "show":
            showing = next((p for p in phases if p["phase"] == args[0] and "show_ms" not in p), None)
            if showing:
                showing["show_ms"] = ms
        elif event == "draw" and showing and showing["draw_ms"] is None:
            glyph = "processing" if showing["phase"] == "ended" else showing["phase"]
            if args[0] == glyph:
                showing["draw_ms"] = ms
        elif event == "drained":
            drained = True
        elif event == "recognition" and not drained:
            heard.append([ms, args[0]])
        elif event == "recognition-error":
            errors += 1
        elif event == "cut":
            cuts.append(args[0])
        elif event == "body":
            transcript = args[0]
        elif event == "playback":
            active, suppressed = map(int, args)
        elif event == "auto-open":
            captures.append(ms)
        elif event == "no-local-voice":
            rejected += 1
        elif event == "end":
            complete = True

    if case in WITH_PLAYBACK and active == 0:
        complete = False
    if loaded is not None and (duration is None or loaded != round(duration * RATE / 1000)):
        complete = False
    openings = [p for i, p in enumerate(phases) if p["phase"] in ("waiting", "recording")
                and (not i or phases[i - 1]["phase"] in ("idle", "ended", "listening", "autoRecording"))]
    listening = [p for p in phases if p["phase"] == "listening"]
    ends = [p for p in phases if p["phase"] == "ended"]
    previews = [p for p in phases if p["phase"] == "stopping"]
    early_previews = sum(p["decision_ms"] < anchors.get("stop", 0) for p in previews)
    preview = previews[early_previews] if early_previews < len(previews) else {}
    rows = []
    for kind, cue, matches in (("wake", wake, openings), ("stop", stop, ends)):
        if not cue:
            continue
        state = matches[0] if matches else {}
        if kind == "wake" and case == "inline":
            state = next((p for p in phases if p["phase"] == "recording"), {})
        anchor = anchors.get(kind)
        early = bool(state and anchor is not None and state["decision_ms"] < anchor)
        recognized, text = next((r for r in reversed(heard) if matches and r[0] <= matches[0]["decision_ms"]), (None, ""))
        correct = len(matches) == 1 and bool(state)
        if kind == "stop" and case in ("auto-click-stop", "auto-room-stop"):
            correct = (correct and not early and not openings and len(captures) == 1
                       and captures[0] < anchor and cuts == ["StandaloneStop"])
            if case == "auto-room-stop" and previews:
                correct = correct and phases.index(state) == phases.index(previews[0]) + 1
        elif kind == "stop":
            correct = correct and not early and len(openings) == 1 and openings[0]["decision_ms"] < state["decision_ms"]
            if case == "fan-stop":
                correct = correct and cuts == ["StandaloneStop"]
        elif case == "inline":
            correct = correct and text.startswith(cue)
        else:
            correct = correct and state["phase"] == "waiting" and text == cue
        if kind == "wake" and case == "auto-wake":
            correct = (correct and len(captures) == len(listening) == 1
                       and listening[0]["decision_ms"] <= captures[0] < state["decision_ms"])
        # Why: a stop after the noise ends only proves the listener can stop in quiet.
        if kind == "stop" and case in ("fan-stop", "auto-room-stop"):
            correct = correct and duration is not None and state["decision_ms"] < duration
        rows.append(dict(kind=kind, correct=correct if complete else None, anchor_ms=anchor,
                         last_recognition_ms=recognized, last_recognition=text,
                         confirmed_ms=state.get("decision_ms") if complete and correct and not early else None,
                         decision_ms=state.get("decision_ms"), audio_ms=state.get("audio_ms"),
                         phase=state.get("phase"), draw_ms=state.get("draw_ms"), premature=early))
    if case == "auto":
        openings = listening + openings
        verified = [p for p in phases if p["phase"] == "autoRecording"]
        correct = len(openings) == len(captures) == len(verified) == 1 and not errors and not ends
        rows.append(dict(kind="auto", correct=correct if complete else None, anchor_ms=anchors["auto"],
                         capture_ms=captures[0] if captures else None,
                         draw_ms=openings[0]["draw_ms"] if openings else None,
                         confirmed_ms=verified[0]["decision_ms"] if complete and correct else None))
    elif not stop and (not wake or body):
        unexpected = max(len(captures), len(listening), len(openings) - int(bool(wake)))
        correct = len(openings) == int(bool(wake)) and not listening and not captures and not ends and not errors
        if case == "video-stop":
            correct = correct and cuts == ["Silence"] and transcript == body
        rows.append(dict(kind="none", correct=correct if complete else None, exposure_ms=duration if complete else None,
                         false_wakes=unexpected if complete else None, false_stops=len(ends) if complete else None))
    if wake or stop or case == "auto":
        rows[-1].update(expected_body=body.replace("[[slnc 120]]", ""), body=(transcript or "") if complete else None)
    for row in rows:
        row.update(source="replay", context=case, painted_ms=None, recognition_errors=errors, complete=complete)
        if row["kind"] != "wake":
            row.update(preview_ms=preview.get("decision_ms"), preview_draw_ms=preview.get("draw_ms"),
                       early_previews=early_previews, preview_count=len(previews))
    rows[0].update(phases=phases, recognitions=heard, cuts=cuts, loaded_samples=loaded,
                   playback_frames=active, suppressed_frames=suppressed, auto_candidates=len(captures),
                   rejected_source=rejected, auto_confirmations=sum(p["phase"] == "autoRecording" for p in phases))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=ROOT / ".build/release/voice-switch")
    parser.add_argument("--audio-dir", type=Path, default=ROOT / ".build/voice-control/audio")
    parser.add_argument("--variant", choices=("baseline", "candidate"), default="candidate")
    parser.add_argument("--case", action="append", choices=CASES)
    parser.add_argument("--rep", type=int, default=1)
    args = parser.parse_args()
    folder = args.audio_dir.resolve()
    folder.mkdir(parents=True, exist_ok=True)
    model = Path.home() / WHISPER
    failed = False
    for case in dict.fromkeys(args.case or CASES):
        with tempfile.TemporaryDirectory(dir=folder) as home:
            config = Path(home) / "config.json"
            settings = dict(CONFIG, dictation={"echoCancellation": case in WITH_PLAYBACK})
            if case == "video-stop":
                settings["dictation"]["endSilenceMs"] = 3500
            if case in ("fan-stop", "auto-click-stop", "auto-room-stop"):
                settings.update(whisperMode=True, stopWords=["ed", STOP, "ストップ"])
            if case in ("auto-wake", "auto-room-stop"):
                # Exercise the same gap probes as actions without a periodic wake check.
                settings.update(earlyWakeMs=60000, whisperMode=True)
            if case == "auto" or case.startswith("auto-"):
                settings["dictation"].update(noWakeWord={"autoIdle": True}, superwhisperMode="replay")
                if case == "auto-room-stop":
                    settings["dictation"]["noWakeWord"]["endSilenceMs"] = 2500
                link = Path(home) / WHISPER
                link.parent.mkdir(parents=True, exist_ok=True)
                link.symlink_to(model)
            config.write_text(json.dumps(settings), encoding="utf-8")
            os.environ.clear()
            os.environ.update(PATH="/usr/bin:/bin", HOME=home, CFFIXED_USER_HOME=home, VOICE_SWITCH_CONFIG=str(config),
                              VOICE_SWITCH_DISABLE_SPEECH_CPP="1")
            if case == "auto-room-stop":
                os.environ["SIMULATE_CHUNK_MS"] = "100"
            anchors, duration, key = {}, None, None
            try:
                wav, reference, anchors, duration = fixture(case, folder)
                key = hashlib.sha256(wav.read_bytes() + (reference.read_bytes() if reference else b"")).hexdigest()
                command = [str(args.binary.resolve()), "--simulate", str(wav), "replay"]
                if reference:
                    command += ["--reference", str(reference)]
                run = subprocess.run(command, text=True, capture_output=True, timeout=45)
                output = run.stdout
                error = f"exit {run.returncode}" if run.returncode else None
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                output, error = "", str(exc)
            rows = grade(case, anchors, duration, output)
            if error or not rows[0]["complete"]:
                failed = True
                error = error or "incomplete replay"
                print(f"{case}: {error}", file=sys.stderr)
            for row in rows:
                if error:
                    row.update(complete=False, correct=None, error=error, confirmed_ms=None)
                row.update(id=f"{case}-{row['kind']}-{args.rep}", input_id=key, variant=args.variant,
                           start_state="recording" if row["kind"] == "stop" else "idle")
                print(json.dumps(row, ensure_ascii=False), flush=True)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
