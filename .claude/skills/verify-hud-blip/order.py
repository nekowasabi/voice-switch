"""Fail when HudBlip-*.cfg no longer keeps the code's order of minVoiceSeconds / minSpeechMs against a blip.

usage: python3 .claude/skills/verify-hud-blip/order.py   (no Java: reads the cfgs and the sources as text)

The model keeps the code's order, not its sizes (SKILL.md "Bounds"): a constant shorter than the shortest measured
blip must be smaller than BlipMax in the cfg, and one at least as long must not. a0f50a5 fixed a cfg left at
BlipMax < MinVoice after f4bf3e9 cut minVoiceSeconds from 1.5 s to 0.09 s; this stops that drift at check time.
Windows has no minVoiceSeconds: the model opens its gate always, so a Windows MinVoice constant fails here too.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
SKILL = ROOT / ".claude/skills/verify-hud-blip"
BLIP_MIN_MS = 725  # shortest HAL run of a non-voice sound, measured 2026-10-28 (SKILL.md)


def grab(path, pattern):
    m = re.search(pattern, (ROOT / path).read_text(encoding="utf-8"), re.M)
    if not m:
        sys.exit(f"FAIL {path}: no match for {pattern!r}; update order.py to the code's new spelling")
    return float(m.group(1))


def cfg(platform):
    text = (SKILL / f"HudBlip-{platform}.cfg").read_text(encoding="utf-8")
    return {k: int(v) for k, v in re.findall(r"^\s*(MinSpeech|MinVoice|BlipMax)\s*=\s*(\d+)", text, re.M)}


def main():
    errors = []

    def same_order(platform, name, code_ms, source):
        c = cfg(platform)
        if (code_ms < BLIP_MIN_MS) != (c[name] < c["BlipMax"]):
            want = "<" if code_ms < BLIP_MIN_MS else ">="
            errors.append(f"HudBlip-{platform}.cfg: {name}={c[name]} BlipMax={c['BlipMax']}, but {source} is {code_ms:g} ms"
                          f" vs the {BLIP_MIN_MS} ms blip: set {name} {want} BlipMax, then rerun check.sh {platform}")

    mac_voice = grab("Sources/voice-switch/MacApp.swift", r"static let minVoiceSeconds = ([\d.]+)$") * 1000
    same_order("mac", "MinVoice", mac_voice, "Listener.minVoiceSeconds (MacApp.swift)")
    # Why: this default opens an automatic session when Silero is missing; the 90 ms Silero path is not in the model.
    mac_speech = grab("Sources/voice-switch/MacDictationSession.swift",
                      r"func hasReachedMinimumSpeech\(.*\{\s*speechFrames >= frames\(ms: minSpeechMs \?\? (\d+)\)$")
    win_speech = grab("dotnet/VoiceSwitch.Windows/DictationRuntime.cs",
                      r"spoken\.Voiced >= Segmenter\.Frames\(config\.MinSpeechMs \?\? (\d+)\) \* Segmenter\.FrameLength\)$")
    same_order("mac", "MinSpeech", mac_speech, "hasReachedMinimumSpeech's default (MacDictationSession.swift)")
    same_order("windows", "MinSpeech", win_speech, "MinSpeechMs default (DictationRuntime.cs)")
    for cs in sorted((ROOT / "dotnet").rglob("*.cs")):
        if "/obj/" not in cs.as_posix() and re.search(r"MinVoice", cs.read_text(encoding="utf-8", errors="ignore"), re.I):
            errors.append(f"{cs.relative_to(ROOT)} has a MinVoice constant; HudBlip.tla opens the Windows gate always:"
                          " model it there and add it to order.py")
    for e in errors:
        print("FAIL", e)
    if errors:
        sys.exit(1)
    print(f"PASS cfg order matches the code (minVoiceSeconds {mac_voice:g} ms, minSpeechMs mac {mac_speech:g} /"
          f" windows {win_speech:g} ms, blip >= {BLIP_MIN_MS} ms)")


main()
