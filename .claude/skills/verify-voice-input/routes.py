#!/usr/bin/env python3
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

sys.path.insert(0, ".claude/skills/verify-voice-switch-mac")
import triage

triage.BIN = str(Path(".build/release/voice-switch").resolve())
triage.EVID = Path(sys.argv[1]).resolve()
triage.EVID.mkdir()
cases = [
    # name, wants_action, self_task, write_text, expected
    ("clear", .95, .95, .05, "done"),
    ("send-now", .95, .95, .05, "done"),
    ("tie", .95, .85, .85, "review"),
    ("close", .95, .72, .69, "review"),
    ("runner-up", .95, .80, .93, "review"),
    ("uncertain", .95, .60, .40, "review"),
    ("no-kind", .95, .20, .20, "review"),
    ("no-intent", .50, .95, .05, "listed"),
]

trials = [(name, {"wants_action": intent, "kind_self_task": task, "kind_write_text": draft}, expected, False)
          for name, intent, task, draft, expected in cases]
trials += [
    ("local-negative", {"needs_local": -.01}, "review", False),
    ("local-over", {"needs_local": 1.01}, "review", False),
    ("note-negative", {"keep_note": -.01}, "review", False),
    ("note-over", {"wants_action": .05, "keep_note": 1.01}, "review", False),
    ("note-one", {"wants_action": .05, "keep_note": 1}, "listed", True),
    ("local-one", {"needs_local": 1}, "listed", False),
]
bad = []
for name, overrides, expected, memo in trials:
    h = triage.Home(name)
    sent = shlex.quote(str(h.dir / "sent.txt"))
    route = {"command": f"cat >> {sent}", "heavy": False, "graceSeconds": 0}
    h.config["dictation"]["triage"]["routes"] = {"self_task": route}
    h.config["dictation"]["triage"]["memo"] = {"command": f"cat >> {shlex.quote(str(h.dir / 'memo.txt'))}"}
    (h.dir / "config.json").write_text(json.dumps(h.config))
    os.environ["CFFIXED_USER_HOME"] = str(h.home)
    answers = triage.sure("self_task") | overrides
    text = "下書きを明日用意して"
    action = {"action": "send"} if name == "send-now" else {}
    run = h.run({"answers": answers, "dictations": [text], "seconds": 2, **action})
    stages = [row["stage"] for row in h.proposals().values()]
    sends = h.lines("sent.txt")
    notes = h.lines("memo.txt")
    ok = (run["exit"] == 0 and text not in run["all"] and stages == [expected] and notes == ([text] if memo else [])
          and sends == ([text] if expected == "done" else []))
    if expected == "done":
        history = h.home / "Library/Application Support/voice-switch/proposals.jsonl"
        result = subprocess.check_output([sys.executable, "scripts/triage_gate_eval.py", "--proposals", history])
        starts = json.loads(result)["proposals"].get("send_starts")
        ok = ok and starts == {"timer": int(not action), "manual": int(bool(action)), "unknown": 0}
        print(name, "send_starts", starts, flush=True)
    print("PASS" if ok else "FAIL", name, stages, "sends", len(sends), "memos", len(notes), flush=True)
    if not ok:
        bad.append(name)
sys.exit(bool(bad))
