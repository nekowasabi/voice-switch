"""Exhaustive Everystate checks and Swift traces. Run from any directory."""

import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SKILLS = ROOT / ".claude/skills"
REQUIRED = {"AudioGate", "Trigger", "MuseRoute", "TargetDelivery", "SessionHandoff"}

# Each non-default configuration names the invariant it must break, or None for a full pass.
CONFIGS = {
    "ConfigLaunch": {"Design": None, "Mutant": "NoLockout"},
    "HudBlip": {"HudBlip-mac": None, "HudBlip-windows": None},
    "MicFallback": {"Current": None, "Design": None},
    "MicLive": {"Design": None, "Current": "LiveMic"},
    "MicPortWindows": {"Design": None, "Current": "SameMicAsMac"},
    "StickyDelivery": {"StickyDelivery": None, "BreakEnter": "EnterOnlyAllowed",
                       "BreakFront": "NeverWrongPaste", "BreakFocus": "NeverWrongPaste",
                       "FindingTmuxMiss": "NeverWrongPaste"},
    "TriageExec": {"design": None, "risk": "StrictNoWrongExecution"},
}


def everystate(*args):
    run = subprocess.run(["everystate", *args], stdout=subprocess.PIPE, text=True)
    try:
        return run.returncode, json.loads(run.stdout)
    except json.JSONDecodeError:
        sys.exit(f"FAIL {args[-1]}: exit {run.returncode}, invalid Everystate output: {run.stdout}")


def check(spec, cfg, broken=None):
    code, result = everystate("-json", "-config", cfg, spec)
    if broken is None:
        if code == 0 and result.get("status") == "ok" and result.get("queue") == 0 and result.get("distinct", 0) > 0:
            print(f"PASS {spec.stem}/{cfg.name}: {result['distinct']} states, depth {result['depth']}")
            return
    elif code == 12 and result.get("status") == "invariant" and result.get("name") == broken and result.get("trace"):
        print(f"EXPECTED {spec.stem}/{cfg.name}: {broken}")
        return
    sys.exit(f"FAIL {spec.stem}/{cfg}: expected {broken or 'exhaustion'}, exit {code}: {result}")


def models():
    specs = sorted(HERE.glob("*.tla"))
    missing = REQUIRED - {spec.stem for spec in specs}
    if missing:
        sys.exit(f"FAIL missing models: {sorted(missing)}")
    for spec in specs:
        cfg = spec.with_suffix(".cfg")
        design = re.sub(r"\\\*.*", "", cfg.read_text())
        if re.search(r"\bCHECK_DEADLOCK\s+FALSE\b", design):
            sys.exit(f"FAIL {cfg}: deadlock checking disabled")
        check(spec, cfg)
        negatives = sorted(HERE.glob(f"{spec.stem}.*.cfg"))
        if not negatives:
            sys.exit(f"FAIL {spec}: missing negative configuration")
        for negative in negatives:
            invariant = negative.stem.split(".")[-1]
            if invariant not in design.split():
                sys.exit(f"FAIL {cfg}: missing {invariant}")
            check(spec, negative, invariant)

    for spec in sorted(SKILLS.rglob("*.tla")):
        for name, broken in CONFIGS.get(spec.stem, {spec.stem: None}).items():
            check(spec, spec.with_name(name + ".cfg"), broken)


def conform(trace, spec, cfg, hidden=0, mismatch=None):
    code, result = everystate("conform", "-json", "-hidden", str(hidden), "-config", cfg, "-trace", trace, spec)
    if mismatch is not None:
        if code == 20 and result.get("status") == "mismatch" and result["line"] == mismatch:
            print(f"EXPECTED {spec.stem}: mismatch at observation {mismatch}")
            return
    elif (code == 0 and result.get("status") == "conforms" and result["ignored"] == 0
          and result["observations"] == result["matched"] > 0):
        print(f"PASS {spec.stem}/{trace.name}: matched {result['matched']}")
        return
    sys.exit(f"FAIL {spec}: exit {code}: {result}")


def delivery(work):
    binary = work / "delivery"
    subprocess.run([sys.executable, "tests/core_sources.py", "triage", "Sources/voice-switch", "swiftc",
                    HERE / "main.swift", "-o", binary], check=True, cwd=ROOT)
    trace = work / "delivery.jsonl"
    with trace.open("w") as output:
        subprocess.run([binary], stdout=output, check=True)
    directory = SKILLS / "verify-triage-execution"
    spec, cfg = directory / "TriageExec.tla", directory / "design.cfg"
    conform(trace, spec, cfg)
    events = [json.loads(line) for line in trace.read_text().splitlines()]
    restart = next(i for i, event in enumerate(events) if event.get("action") == "Restart")
    events[restart]["state"]["stage"]["u2"] = "pending"
    trace.write_text("".join(json.dumps(event) + "\n" for event in events))
    conform(trace, spec, cfg, mismatch=restart + 1)


def muse(work):
    run = subprocess.run([sys.executable, "tests/triage_muse_cases.py"], cwd=ROOT, text=True, stdout=subprocess.PIPE)
    if run.returncode:
        sys.exit(f"FAIL J1: {run.stdout}")
    rows = {fields[1]: fields[2:] for fields in map(str.split, run.stdout.splitlines()) if fields[:1] == ["J1"]}
    # J1 observes only the final proposal and the mock sender, not the three intermediate steps.
    for call in ("none", "named"):
        trace = work / f"J1-{call}.json"
        stage, kind, index, command = rows[call]
        if stage != "done" or kind != "look_up":
            sys.exit(f"FAIL J1 {call}: {rows[call]}")
        state = {"speech": "request", "call": call, "keep": 6, "catalog": "muse",
                 "phase": "finished", "timer": "expired",
                 "choice": {"0": "named", "1": "muse"}[index], "sent": {"assistant": "muse", "search": "named"}[command]}
        trace.write_text(json.dumps([{"action": "Finish", "state": state}]))
        conform(trace, HERE / "MuseRoute.tla", HERE / "MuseRoute.cfg", hidden=3)
    for check in ("oldDefault", "switched"):
        trace = work / f"J1-{check}.json"
        stage, kind, index, command = rows[check]
        if kind != "look_up" or index != "0" or command != "-":
            sys.exit(f"FAIL J1 {check}: {rows[check]}")
        state = {"speech": "request", "call": "none", "catalog": "muse", "choice": "other",
                 "phase": stage, "check": check, "timer": "waiting", "sent": "none"}
        trace.write_text(json.dumps([{"action": "Restore", "state": state}]))
        conform(trace, HERE / "MuseRoute.tla", HERE / "MuseRoute.cfg", hidden=3)


if __name__ == "__main__":
    models()
    with tempfile.TemporaryDirectory() as tmp:
        delivery(Path(tmp))
        muse(Path(tmp))
