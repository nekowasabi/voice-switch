#!/usr/bin/env python3
import json
import os
from pathlib import Path
import shlex
import sys

sys.path.insert(0, ".claude/skills/verify-voice-switch-mac")
import triage

triage.BIN = str(Path(".build/release/voice-switch").resolve())
triage.EVID = Path(sys.argv[1]).resolve()
triage.EVID.mkdir()
cases = [
    # name, wants_action, self_task, write_text, expected
    ("clear", .95, .95, .05, "done"),
    ("tie", .95, .85, .85, "review"),
    ("close", .95, .72, .69, "review"),
    ("runner-up", .95, .80, .93, "review"),
    ("uncertain", .95, .60, .40, "review"),
    ("no-kind", .95, .20, .20, "review"),
    ("no-intent", .50, .95, .05, "listed"),
]

bad = []
for name, intent, task, draft, expected in cases:
    h = triage.Home(name)
    sent = shlex.quote(str(h.dir / "sent.txt"))
    route = {"command": f"cat >> {sent}", "heavy": False, "graceSeconds": 0}
    h.config["dictation"]["triage"]["routes"] = {"self_task": route}
    (h.dir / "config.json").write_text(json.dumps(h.config))
    os.environ["CFFIXED_USER_HOME"] = str(h.home)
    answers = triage.sure("self_task") | {"wants_action": intent, "kind_self_task": task, "kind_write_text": draft}
    text = "下書きを明日用意して"
    run = h.run({"answers": answers, "dictations": [text], "seconds": 2})
    stages = [row["stage"] for row in h.proposals().values()]
    sends = h.lines("sent.txt")
    ok = (run["exit"] == 0 and text not in run["all"] and stages == [expected]
          and sends == ([text] if expected == "done" else []))
    print("PASS" if ok else "FAIL", name, stages, "sends", len(sends), flush=True)
    if not ok:
        bad.append(name)
sys.exit(bool(bad))
