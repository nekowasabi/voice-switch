#!/usr/bin/env python3
"""Check macOS URL wiring; optionally require executable Swift regressions."""
import argparse
import pathlib
import shutil
import subprocess
import tempfile
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "parity"))
from run_parity import SourceTree, extract_braced_body

root = pathlib.Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument("--require-swift", action="store_true")
args = parser.parse_args()
# shortcut: both pane-routing call forms are accepted while the DeliveredNotListed fix lands (docs/renewal-2026-11-29); drop the old one once MacApp.swift uses deliverWakeDictation.
ROUTE_MARKERS = ("let route = await routeDictation(result)", "let route = await deliverWakeDictation(")


def route_marker(source):
    return next((m for m in ROUTE_MARKERS if m in source), ROUTE_MARKERS[0])


def check_wiring(repo):
    mac = repo.code("Sources/voice-switch/MacApp.swift")
    main = repo.code("Sources/voice-switch/main.swift")
    platform = repo.code("Sources/voice-switch/Platform.swift")
    config = repo.code("Sources/voice-switch/Config.swift")
    assert "Platform.runMacAction(config.cfg)" in mac, "wake must dispatch URL action"
    assert "Platform.runMacAction(config.cfg, stop: true)" in mac, "stop must dispatch URL action"
    assert "guard Platform.runMacAction(cfg, wait: true) else { exit(1) }" in main, "--fire must report URL failure"
    body = extract_braced_body(platform, r"static func runMacAction[^\{]*\{")
    assert "stop ? cfg.macOS?.stopURL : cfg.macOS?.wakeURL" in body
    assert "return runURLProcess(urlProcess(url), wait: wait)" in body, "URL branch must return without fallback"
    assert "runCommand(stop ? (cfg.stopCommand ?? defaultSuperwhisperToggle) : cfg.command)" in body
    url_body = extract_braced_body(platform, r"static func urlProcess[^\{]*\{")
    assert '"/usr/bin/open"' in url_body and "url.openArguments" in url_body
    assert "let process = Process()" in url_body, "each dispatch needs a fresh Process"
    assert "runCommand" not in url_body and '"/bin/sh"' not in url_body
    assert 'var openArguments: [String] { ["-g", "--", rawValue] }' in config
    runner = extract_braced_body(platform, r"static func runURLProcess[^\{]*\{")
    assert "return process.terminationStatus == 0" in runner
    consume = extract_braced_body(mac, r"private func consume[^\{]*\{")
    # Which set an utterance wakes is behavior: tests/parity/fixtures/wake_verdict.json runs it on Swift and C#.
    assert "handoffBusy" in consume, "action selection must skip while a handoff is in flight"
    assert "let start =" in consume and "if isHead && start == nil" in consume
    assert "var action: WakeAction? = nil" in mac
    submit = extract_braced_body(mac, r"private func submit[^\{]*\{")
    assert "action: d.action" in submit
    # Up to the return type: a default argument (`stillCurrent: () -> Bool = { true }`) has a brace of its own.
    handoff = extract_braced_body(mac, r"func handoff\(.*?-> HandoffOutcome \{")
    assert "Macrowhisper.prepare" not in handoff
    assert "guard modeRequested, superwhisperAutoPasteDisabled" in handoff
    mode_override = "action == nil ? nil : action?.superwhisperMode ?? cfg.superwhisperMode"
    enter_mode = "enterSuperwhisperMode(wantedMode, target: target)"
    assert mode_override in handoff and enter_mode in handoff
    assert handoff.index(mode_override) < handoff.index(enter_mode)
    # Wake actions and triage routes share executeWakeAction; handoff runs it without waiting, before pane routing.
    run_action = ("_ = await executeWakeAction(action, text: result, app: target?.bundleIdentifier,\n"
                  "                                    onNotSent: { DictationHistory.shared.reopenForTriage(sessionID) })")
    # An action is journaled as action and enters history before it runs: the row survives a quit during a POST, never reaches
    # triage (a POST the receiver already processed is not sent again), and a refused add (history cleared) skips the action.
    # Only a failure before anything left the machine reopens it for triage (tests/macos/WakeActionTriage).
    note_action = "DictationJournal.note(sessionID, delivery: .action)"
    add_action = "guard DictationHistory.shared.add(id: sessionID, text: result, origin: origin, expectedGeneration: historyGeneration, policy: transcriptPolicy) else { return .delivered }\n        " + run_action
    assert note_action in handoff and add_action in handoff
    assert handoff.index(note_action) < handoff.index(add_action)
    route_call = route_marker(handoff)
    assert run_action in handoff and route_call in handoff
    action_pos = handoff.index(run_action)
    route_pos = handoff.index(route_call)
    assert action_pos < route_pos and "return .delivered" in handoff[action_pos:route_pos]
    assert "func executeWakeAction(_ action: WakeAction, text: String, app: String?, wait: Bool = false" in mac, \
        "a wake action must not hold up the handoff"
    execute = extract_braced_body(mac, r"func executeWakeAction\(.*?-> Bool \{")
    assert "case .open(let url)" in execute and "Platform.urlProcess(url)" in execute
    assert "process.arguments = action.openArguments(input: text)" in execute
    assert "Platform.runURLProcess(process, wait: wait" in execute
    assert "case .command(let command)" in execute, "command action must have its own delivery"
    assert "Platform.runCommand(command, stdin: text" in execute, "command action must get the dictation on stdin"
    assert '"VOICE_SWITCH_APP": app' in execute, "command action must name the dictation target app"
    # The other two journal mappings (PR R1): a sticky paste that pasted nothing and a local paste that failed are history.
    assert "var journalDelivery: JournalDelivery { .reached(paneID == nil ? .sticky : .pane, delivered: state.deliveries > 0) }" in mac
    local = extract_braced_body(mac, r"private func transcribeToHistory[^\{]*\{")
    assert "return .reached(.paste, delivered: await MainActor.run { pasteDictation(text, target: target) })" in local

repo = SourceTree(root)
check_wiring(repo)
mac_source = repo.read("Sources/voice-switch/MacApp.swift")
print("URL action static call-chain checks passed", flush=True)
mutations = [
    ("MacApp.swift", "Platform.runMacAction(config.cfg)"),
    ("MacApp.swift", "Platform.runMacAction(config.cfg, stop: true)"),
    ("main.swift", "else { exit(1) }"),
    ("Platform.swift", "stop ? cfg.macOS?.stopURL : cfg.macOS?.wakeURL"),
    ("Platform.swift", "return runURLProcess(urlProcess(url), wait: wait)"),
    ("Platform.swift", "runCommand(stop ? (cfg.stopCommand ?? defaultSuperwhisperToggle) : cfg.command)"),
    ("Platform.swift", "return process.terminationStatus == 0"),
    ("Platform.swift", '"/usr/bin/open"'),
    ("Config.swift", '["-g", "--", rawValue]'),
    ("MacApp.swift", "handoffBusy"),
    ("MacApp.swift", "var action: WakeAction? = nil"),
    ("MacApp.swift", "action: d.action"),
    ("MacApp.swift", "guard modeRequested, superwhisperAutoPasteDisabled"),
    ("MacApp.swift", "action == nil ? nil : action?.superwhisperMode ?? cfg.superwhisperMode"),
    ("MacApp.swift", "enterSuperwhisperMode(wantedMode, target: target)"),
    ("MacApp.swift", "case .open(let url)"),
    ("MacApp.swift", "Platform.urlProcess(url)"),
    ("MacApp.swift", "Platform.runURLProcess(process, wait: wait"),
    ("MacApp.swift", "app: String?, wait: Bool = false"),
    ("MacApp.swift", "case .command(let command)"),
    ("MacApp.swift", "Platform.runCommand(command, stdin: text"),
    ("MacApp.swift", '"VOICE_SWITCH_APP": app'),
    ("MacApp.swift", "process.arguments = action.openArguments(input: text)"),
    ("MacApp.swift", "reopenForTriage(sessionID) })\n        return .delivered\n"),
    ("MacApp.swift", "DictationJournal.note(sessionID, delivery: .action)"),
    ("MacApp.swift", "else { return .delivered }\n        _ = await executeWakeAction(action"),
    ("MacApp.swift", "delivered: state.deliveries > 0"),
    ("MacApp.swift", "return .reached(.paste, delivered:"),
    ("MacApp.swift", "if isHead && start == nil"),
    ("MacApp.swift", route_marker(mac_source)),
]
for filename, marker in mutations:
    path = "Sources/voice-switch/" + filename
    original = repo.read(path)
    assert marker in original, "mutation setup failed"
    changed = original.replace(marker, "REMOVED_FOR_TEST")
    try:
        check_wiring(SourceTree(root, {path: changed}))
    except AssertionError:
        continue
    raise AssertionError("mutation was not detected: " + marker)
print(f"URL static mutation checks passed: {len(mutations)} (source copies only)", flush=True)
if not shutil.which("swiftc"):
    print("SKIP: swiftc unavailable; Swift behavior tests were NOT run")
    sys.exit(1 if args.require_swift else 0)
with tempfile.TemporaryDirectory(prefix="voice-switch-url-test-") as temp:
    binary = pathlib.Path(temp) / "url-actions"
    subprocess.run([sys.executable, str(root / "tests/core_sources.py"), "journal", str(root / "Sources/voice-switch"),
                    "swiftc", "-module-name", "voice_switch", "-module-cache-path", str(pathlib.Path(temp) / "module-cache"),
                    str(root / "tests/url-actions/main.swift"), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
