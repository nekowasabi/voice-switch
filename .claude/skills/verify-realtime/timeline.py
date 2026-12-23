#!/usr/bin/env python3
"""Per-recording timeline from ~/Library/Logs/voice-switch.log: when the user could see the recording start.

Usage: timeline.py [--since 2026-12-20T03:00] [--log PATH]
Each row is one automatic or wake recording. Times are ms after the session opened. "-" means it never happened.
"""
import argparse, datetime as dt, pathlib, re, statistics

p = argparse.ArgumentParser()
p.add_argument("--since", default="")
p.add_argument("--log", default=str(pathlib.Path.home() / "Library/Logs/voice-switch.log"))
p.add_argument("--keys", default=str(pathlib.Path.home() / "Library/Logs/hammerspoon-cmdj.log"))
args = p.parse_args()

LINE = re.compile(r"^(\d{4}-\d\d-\d\dT[\d:.]+)Z (.*)$")
SID = re.compile(r"sid=([0-9a-f]{8})")
EVENTS = [  # column, pattern on a line carrying the session id
    ("confirmed", "automatic confirmed by agreed words"),
    ("end", "dictation session: end reason="),
]
HUD = {"listening": "hudWait", "autoRecording": "hudRec", "recording": "hudRec"}

def ts(s):
    return dt.datetime.fromisoformat(s)

sessions, order, current = {}, [], None
for raw in open(args.log, encoding="utf-8", errors="replace"):
    m = LINE.match(raw.rstrip("\n"))
    if not m or m.group(1) < args.since:
        continue
    t, msg = ts(m.group(1)), m.group(2)
    sid = SID.search(msg)
    sid = sid.group(1) if sid else None
    if sid and msg.startswith("dictation session: ") and " rule=" in msg and "end reason" not in msg and "confirmed" not in msg:
        sessions[sid] = {"open": t, "rule": re.search(r"rule=(\w+)", msg).group(1)}
        order.append(sid)
        current = sid
        continue
    # "hud: shown X" is written after drawing; older logs only have "hud: X phase=", written just before it.
    if msg.startswith("hud: ") and current and (msg.startswith("hud: shown ") or " phase=" in msg):
        s = sessions[current]
        label = msg.split()[2] if msg.startswith("hud: shown ") else msg.split()[1]
        col = HUD.get(label)
        if col and col not in s and "end" not in s:
            s[col] = t
        continue
    if not sid or sid not in sessions:
        continue
    s = sessions[sid]
    for col, pat in EVENTS:
        if pat in msg and col not in s:
            s[col] = t
            if col == "end":
                s["reason"] = re.search(r"reason=(\w+)", msg).group(1)
    if "file handoff: delivery=" in msg:
        s["route"] = "file:" + msg.split("delivery=")[1].split()[0]
    if msg.startswith("dictation dropped") or msg.startswith("dictation cancelled"):
        s["route"] = msg.split(":")[0].split(" sid=")[0].replace("dictation ", "")

cols = ["hudWait", "confirmed", "hudRec", "end"]
def ms(s, col):
    return int((s[col] - s["open"]).total_seconds() * 1000) if col in s else None

print("| open (UTC) | rule | " + " | ".join(cols) + " | reason | route |")
print("|" + "---|" * (len(cols) + 4))
for sid in order:
    s = sessions[sid]
    if "confirmed" not in s and s["rule"] == "auto_b":
        continue  # unconfirmed automatic sessions never showed the user a recording
    vals = [ms(s, c) for c in cols]
    print(f"| {s['open'].strftime('%H:%M:%S')} | {s['rule']} | " + " | ".join("-" if v is None else str(v) for v in vals)
          + f" | {s.get('reason', '-')} | {s.get('route', '-')} |")

def stat(name, a, b):
    xs = [ms(s, b) - ms(s, a) for s in sessions.values() if a in s and b in s]
    if xs:
        xs.sort()
        print(f"- {name}: n={len(xs)} median={int(statistics.median(xs))} p90={xs[int(0.9 * (len(xs) - 1))]} max={xs[-1]}")
    else:
        print(f"- {name}: n=0")

shown = [s for s in sessions.values() if "confirmed" in s or s["rule"] != "auto_b"]
print()
print(f"recordings shown to the user: {len(shown)}")
stat("open -> waiting HUD", "open", "hudWait")
stat("open -> confirmed", "open", "confirmed")
stat("confirmed -> recording HUD", "confirmed", "hudRec")

# Cmd+J (Hammerspoon): press -> toggle key sent -> the HUD voice-switch shows when it notices Superwhisper recording.
def lines(path):
    try:
        for raw in open(path, encoding="utf-8", errors="replace"):
            m = LINE.match(raw.rstrip("\n"))
            if m and m.group(1) >= args.since:
                yield ts(m.group(1)), m.group(2)
    except FileNotFoundError:
        return

keys = list(lines(args.keys))
huds = [(t, msg) for t, msg in lines(args.log) if msg.startswith("hud: shown ")]
presses = [t for t, msg in keys if msg == "cmdj: pressed"]
if presses:
    print()
    print("| Cmd+J pressed (UTC) | toggle sent ms | HUD ms | HUD |")
    print("|---|---|---|---|")
    sent_ms, hud_ms = [], []
    for i, t in enumerate(presses):
        limit = presses[i + 1] if i + 1 < len(presses) else t + dt.timedelta(seconds=10)
        sent = next((k for k, msg in keys if msg == "cmdj: toggle sent" and t <= k < limit), None)
        hud = next(((h, msg) for h, msg in huds if t <= h < limit), None)
        s = int((sent - t).total_seconds() * 1000) if sent else None
        h = int((hud[0] - t).total_seconds() * 1000) if hud else None
        if s is not None: sent_ms.append(s)
        if h is not None: hud_ms.append(h)
        print(f"| {t.strftime('%H:%M:%S.%f')[:-3]} | {'-' if s is None else s} | {'-' if h is None else h} | {hud[1].split()[2] if hud else '-'} |")
    for name, xs in (("Cmd+J -> toggle sent", sent_ms), ("Cmd+J -> HUD", hud_ms)):
        xs.sort()
        print(f"- {name}: n={len(xs)}" + (f" median={int(statistics.median(xs))} max={xs[-1]}" if xs else ""))
