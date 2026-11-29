#!/bin/sh
# The check to run after every change (under 120 s). CHECK_FULL=1 adds the TLA+ models, locally only. Stops at the first failure.
# Heavier checks (mutants, the real binary in --simulate) run before a PR only: see .claude/skills/verify-triage-execution.
set -eu
cd "$(dirname "$0")/.."
start=$(date +%s); slow=""; slowest=0
step() {
  printf '== %s\n' "$1"; t=$(date +%s); name=$1; shift; "$@"
  d=$(( $(date +%s) - t )); if [ "$d" -gt "$slowest" ]; then slowest=$d; slow=$name; fi
}
# Why: the TLA+ models take tens of seconds and should not spend CI minutes, so they run on this machine only:
# CHECK_FULL=1 runs them (the pre-push hook sets it). Every-change runs skip them to stay under the 120 s budget.
full=false; if [ "${CHECK_FULL:-}" = 1 ]; then full=true; fi
model() {
  if [ "${full}" = true ]; then step "$@"; else printf '== %s: SKIP, run CHECK_FULL=1 sh tests/check.sh (pre-push does)\n' "$1"; fi
}
step "budget (model size)" sh tests/budget.sh
step "diff rules" sh tests/diff_rules.sh
step "verification coverage" sh tests/coverage_gate.sh
step "swift core boundary" python3 tests/core_sources.py check
step "journal boundary entries" python3 tests/boundary_entries.py
step "boundary list matches the code" python3 tests/boundary_list.py
# Why: nothing ran this proof, so it went stale for seven weeks (a18e184 dropped the paste it required).
step "pane route proof (source anchors, fixtures)" python3 scripts/pane_route_proof.py
step "python tests" python3 -m unittest discover -s tests -p 'test_*.py'
step "swift triage (truth table, reducer, request, routes)" sh tests/triage/run.sh
# Why: each model takes 1-5 s, so every change runs them all instead of choosing. Run one at a time:
# verify-meet-pause-windows failed (exit 150) when started beside the other TLC runs on 2026-11-23.
model "tla+ send path" sh .claude/skills/verify-triage-execution/check.sh design
model "tla+ hud blip (mac)" sh .claude/skills/verify-hud-blip/check.sh mac
model "tla+ hud blip (windows)" sh .claude/skills/verify-hud-blip/check.sh windows
model "tla+ hud noise" sh .claude/skills/verify-hud-noise/check.sh
model "tla+ meet pause (mac)" sh .claude/skills/verify-meet-pause/check.sh
model "tla+ meet pause (windows)" sh .claude/skills/verify-meet-pause-windows/check.sh
model "tla+ mic fallback" sh .claude/skills/verify-mic-fallback/check.sh
model "tla+ mic live (zeros)" sh .claude/skills/verify-mic-live/check.sh .claude/skills/verify-mic-live/MicLive.tla Design
model "tla+ mic port (windows)" sh .claude/skills/verify-mic-port-windows/check.sh .claude/skills/verify-mic-port-windows/MicPortWindows.tla Design
model "tla+ sticky delivery" sh .claude/skills/verify-sticky-mode/check.sh
step "wake allowances" sh .claude/skills/verify-wake-allowances/check.sh
step "journal append" bash .claude/skills/verify-journal-append/run.sh check
step "swift macOS dictation session" sh tests/macos/MacDictationSession/run.sh
step "swift listening policy" sh tests/macos/ListeningPolicy/run.sh
step "swift HUD view" sh tests/macos/HudView/run.sh
step "swift pane triage (DeliveredNotListed)" sh tests/macos/PaneTriage/run.sh
step "swift recognition slot" sh tests/macos/RecognitionSlot/run.sh
step "swift superwhisper result" sh tests/macos/SuperwhisperResult/run.sh
step "swift config unknown keys" sh tests/macos/ConfigUnknownKeys/run.sh
step "url actions" make url-test
step "config launch compat" sh .claude/skills/verify-config-launch/check.sh
step "config launch compat (windows)" sh .claude/skills/verify-config-launch/windows.sh
step "build" make build
step "swift --check names unknown keys (real binary)" sh tests/macos/ConfigUnknownKeys/binary.sh
total=$(( $(date +%s) - start ))
# Why: the budget keeps every-change runs fast; a full run before a push is allowed to take longer.
if [ "${full}" = false ] && [ "${total}" -gt "${CHECK_BUDGET_SECONDS:-120}" ]; then
  echo "FAIL quick checks took ${total} s, over ${CHECK_BUDGET_SECONDS:-120} s. Slowest: $slow (${slowest} s). Move it to the pre-PR list in .claude/skills/verify-triage-execution/SKILL.md instead of adding time here." >&2
  exit 1
fi
echo "PASS all quick checks (${total} s)"