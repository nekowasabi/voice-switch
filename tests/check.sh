#!/bin/sh
# The check to run after every change (under 120 s). CHECK_FULL=1 adds the TLA+ models, locally only.
# The static gates run together and name every failure; models stop at the first failure. The other steps then run side by side and every failing one is named.
# Heavier checks (mutants, the real binary in --simulate) run before a PR only: see .claude/skills/verify-triage-execution.
set -eu
cd "$(dirname "$0")/.."
start=$(date +%s); slow=""; slowest=0; side=false; collect_gates=false; gate_failed=""
note() { # note <name> <seconds>: print a step's duration and keep the slowest for the budget message
  printf -- '-- %s: %s s\n' "$1" "$2"; if [ "$2" -gt "${slowest}" ]; then slowest=$2; slow=$1; fi
}
step() {
  if [ "${side}" = true ]; then spawn "$@"; return; fi
  printf '== %s\n' "$1"; t=$(date +%s); name=$1; shift
  if [ "${collect_gates}" = true ]; then
    rc=0; "$@" || rc=$?
    now=$(date +%s); note "${name}" $(( now - t ))
    if [ "${rc}" -ne 0 ]; then
      echo "FAIL ${name} (exit ${rc})" >&2
      gate_failed="${gate_failed}${gate_failed:+; }${name}"
    fi
    return
  fi
  "$@"
  now=$(date +%s); note "${name}" $(( now - t ))
}
# Why: the TLA+ models take tens of seconds and should not spend CI minutes, so they run on this machine only:
# CHECK_FULL=1 runs them (the pre-push hook sets it). Every-change runs skip them to stay under the 120 s budget.
full=false; if [ "${CHECK_FULL:-}" = 1 ]; then full=true; fi
model() {
  if [ "${full}" = true ]; then step "$@"; else printf '== %s: SKIP, run CHECK_FULL=1 sh tests/check.sh (pre-push does)\n' "$1"; fi
}
# Why: the scripts use 3.11 features (datetime.UTC); on macOS's 3.9 every Python step died with an unrelated traceback.
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
  pyver=$(python3 --version 2>&1)
  echo "FAIL python3 is ${pyver}; tests need 3.11+ (macOS CI uses 3.11): put a newer python3 first on PATH" >&2
  exit 1
fi
# Why: macOS ships a /usr/bin/java stub that exists without any Java, so run each tool instead of looking for it.
for tool in "java -version" "dotnet --version"; do
  if ! sh -c "${tool}" >/dev/null 2>&1; then
    echo "FAIL '${tool}' does not run; tests need ${tool%% *} on PATH (with mise: mise exec java dotnet -- sh tests/check.sh)" >&2
    exit 1
  fi
done
# Why: CI skips the TLA+ models, so a clone without the pre-push hook never runs them and they drift from the code unseen.
hook=$(git rev-parse --git-path hooks/pre-push)
if [ "${CI:-}" != true ] && { [ ! -x "${hook}" ] || [ ! "${hook}" -ef .githooks/pre-push ]; }; then
  echo "FAIL the pre-push hook is off, so nothing runs the TLA+ models before a push: run make hooks" >&2
  exit 1
fi
collect_gates=true
step "budget (model size)" sh tests/budget.sh
step "diff rules" sh tests/diff_rules.sh
step "verification coverage" sh tests/coverage_gate.sh
step "swift core boundary" python3 tests/core_sources.py check
step "journal boundary entries" python3 tests/boundary_entries.py
step "os boundary entries" python3 tests/boundary_os_entries.py
step "boundary list matches the code" python3 tests/boundary_list.py
# Why: these ran after the TLA+ models, so a push spent minutes before naming an unregistered model (2026-12-23).
step "model registration, anchors and source-text checks" python3 -m unittest tests/test_models_run.py tests/test_model_anchors.py tests/test_source_text_checks.py
collect_gates=false
if [ -n "${gate_failed}" ]; then
  echo "FAIL gates: ${gate_failed}" >&2
  exit 1
fi
# Why: nothing ran these drives of the verify skills, so #162 broke them and they stayed broken until the next nightly run.
# One scratch root per checkout: two worktrees may run this file at once.
export VS_VERIFY_ROOT="${PWD}/.build/verify" VS_AWL_VERIFY_ROOT="${PWD}/.build/verify-awl"
step "early wake markers (verify skill)" bash .claude/skills/verify-action-wake-latency/verify.sh drive awl-mac-early
step "hud glyph names (verify skill)" sh .claude/skills/verify-voice-switch-mac/hud-names.sh .build/verify/hud
# Why: nothing ran this proof, so it went stale for seven weeks (a18e184 dropped the paste it required).
step "pane route proof (source anchors, fixtures)" python3 scripts/pane_route_proof.py
# Why: nothing ran these either, and 281bab0 and cdc939d left two of them failing on main (R11).
step "superwhisper mode proof (source anchors)" python3 scripts/superwhisper_mode_proof.py
step "grokbot swift mirror (baseline)" python3 .claude/skills/verify-voice-switch-grokbot/swift_mirror.py baseline
step "grokbot swift mirror (grokbot)" python3 .claude/skills/verify-voice-switch-grokbot/swift_mirror.py grokbot
step "sticky anchors (model to code)" sh .claude/skills/verify-sticky-mode/anchors.sh
# Why: f4bf3e9 cut minVoiceSeconds below the blip and the cfg kept the old order until a0f50a5; needs no Java.
step "hud blip cfg order (model to code)" python3 .claude/skills/verify-hud-blip/order.py
model "voice control statecharts and Swift traces" python3 tests/voice-control/check.py
model "stop-word deadline and recovery" python3 -B .claude/skills/verify-stop-word/verify.py models
# Why: each model takes 1-5 s, so every change runs them all instead of choosing. Run one at a time, and before the
# side-by-side steps: verify-meet-pause-windows failed (exit 150) when started beside the other TLC runs on 2026-11-23.
model "tla+ send path" sh .claude/skills/verify-triage-execution/check.sh design
model "tla+ named destination" sh .claude/skills/verify-triage-call-names/check.sh
model "tla+ automatic routing" sh .claude/skills/verify-voice-input/verify.sh model
model "tla+ hud blip (mac)" sh .claude/skills/verify-hud-blip/check.sh mac
model "tla+ hud blip (windows)" sh .claude/skills/verify-hud-blip/check.sh windows
model "tla+ transcript preservation" sh .claude/skills/verify-voice-input/preserve.sh
model "tla+ hud noise" sh .claude/skills/verify-hud-noise/check.sh
model "tla+ autowake mic parity" sh .claude/skills/verify-autowake-mic-parity/check.sh
model "tla+ meet pause (mac)" sh .claude/skills/verify-meet-pause/check.sh
model "tla+ meet pause (windows)" sh .claude/skills/verify-meet-pause-windows/check.sh
model "tla+ mic fallback" sh .claude/skills/verify-mic-fallback/check.sh
model "tla+ mic live (zeros)" sh .claude/skills/verify-mic-live/check.sh .claude/skills/verify-mic-live/MicLive.tla Design
model "tla+ mic port (windows)" sh .claude/skills/verify-mic-port-windows/check.sh .claude/skills/verify-mic-port-windows/MicPortWindows.tla Design
model "tla+ sticky delivery" sh .claude/skills/verify-sticky-mode/check.sh
# Why: removing a guard, including the F1 terminal guard, must still produce a counterexample.
model "tla+ sticky breaks" sh .claude/skills/verify-sticky-mode/break.sh
model "tla+ sticky field fallback regression" sh .claude/skills/verify-sticky-mode/finding.sh
model "tla+ hud noise break" sh .claude/skills/verify-hud-noise/break.sh
model "tla+ hud blip break" sh .claude/skills/verify-hud-blip/break.sh
model "tla+ boundary (mac utterance)" sh .claude/skills/verify-voice-switch-mac/boundary/check.sh
model "tla+ boundary break" sh .claude/skills/verify-voice-switch-mac/boundary/break.sh

# Why: run one after another these steps took 124-134 s (2026-11-30), over the budget; each compiles its own harness
# into its own temp dir, so from here on step starts them side by side. Each keeps its output in its own log, printed
# with its result once all have ended; a failing step does not stop the others.
logs=$(mktemp -d)
trap 'rm -rf "${logs}"' EXIT
# Why: background steps ignore SIGINT in a non-interactive shell, so Ctrl-C would leave them compiling.
trap 'trap - INT TERM; kill 0' INT TERM
spawned=0
spawn() { # spawn <name> <cmd...>: run in the background; writes <n>.name, <n>.log and <n>.rc ("<exit> <seconds>")
  spawned=$(( spawned + 1 )); f=${logs}/$(printf '%02d' "${spawned}"); printf '%s\n' "$1" > "${f}.name"; shift
  ( t=$(date +%s); rc=0; "$@" > "${f}.log" 2>&1 || rc=$?; now=$(date +%s); echo "${rc} $(( now - t ))" > "${f}.rc" ) &
}
side=true
step "build" make build
step "wake allowances" sh .claude/skills/verify-wake-allowances/check.sh
step "python tests" python3 -m unittest discover -s tests -p 'test_*.py'
step "swift triage (truth table, reducer, request, routes)" sh tests/triage/run.sh
step "journal append" bash .claude/skills/verify-journal-append/run.sh check
step "swift macOS dictation session" sh tests/macos/MacDictationSession/run.sh
step "wake timing and word boundaries" sh tests/macos/WakeStart/run.sh
step "wake completion after the last syllable" sh tests/macos/WakePrediction/run.sh
step "stop timing and cancellation" sh tests/macos/StopWord/run.sh
step "playback reference and output changes" sh tests/macos/SystemAudioTap/run.sh
step "voice control scoring" python3 tests/voice-control/test_score.py
if [ "${full}" = false ]; then
    step "Jev memo and Muse routes" python3 tests/triage_muse_cases.py
fi
step "swift playback echo canceller" sh tests/macos/PlaybackEchoCanceller/run.sh
step "swift listening policy" sh tests/macos/ListeningPolicy/run.sh
step "swift HUD view" sh tests/macos/HudView/run.sh
step "swift paste field" sh tests/macos/PasteField/run.sh
step "swift paste replacement" sh tests/macos/PasteReplacement/run.sh
step "swift pane triage (DeliveredNotListed)" sh tests/macos/PaneTriage/run.sh
step "swift wake action triage (unsent action reopened)" sh tests/macos/WakeActionTriage/run.sh
step "swift voice target (simulated field and send key)" sh tests/macos/VoiceTarget/run.sh
step "swift recognition slot" sh tests/macos/RecognitionSlot/run.sh
step "swift superwhisper result" sh tests/macos/SuperwhisperResult/run.sh
step "swift spoken stop" sh tests/macos/SpokenStop/run.sh
step "swift superwhisper paste mode" sh tests/macos/SuperwhisperResult/run-paste-mode.sh
step "swift config unknown keys" sh tests/macos/ConfigUnknownKeys/run.sh
step "swift sticky step" sh tests/macos/StickyMode/run.sh
step "url actions" make url-test
# Why: this step runs one TLC model of its own; the models above have ended, so it is the only TLC running.
step "config launch compat" sh .claude/skills/verify-config-launch/check.sh
# Why: binary.sh checks the binary make build leaves in .build/release, and windows.sh builds
# dotnet/VoiceSwitch.Windows.Core into the same obj/ as the wake allowances step, so both start after those end.
wait
step "swift --check names unknown keys (real binary)" sh tests/macos/ConfigUnknownKeys/binary.sh
step "isolated replay and HUD timing" python3 tests/voice-control/replay_test.py
step "config launch compat (windows)" sh .claude/skills/verify-config-launch/windows.sh
wait
# Why: it builds VoiceSwitch.Windows.Core into the same obj/ as windows.sh, so it starts after that ends.
step "windows cli on this host (verify skill)" bash .claude/skills/verify-voice-switch-dotnet/verify.sh cli -- --self-test
wait
failed=""
for f in "${logs}"/*.name; do
  f=${f%.name}; name=$(cat "${f}.name")
  printf '== %s\n' "${name}"; cat "${f}.log"
  if [ -f "${f}.rc" ]; then read -r rc secs < "${f}.rc"; else rc="none (did not finish)"; secs=0; fi
  note "${name}" "${secs}"
  if [ "${rc}" != 0 ]; then echo "FAIL ${name} (exit ${rc})"; failed="${failed}${failed:+; }${name}"; fi
done
if [ -n "${failed}" ]; then
  echo "FAIL steps: ${failed}" >&2
  exit 1
fi
total=$(( $(date +%s) - start ))
# Why: the budget keeps every-change runs fast; a full run before a push is allowed to take longer.
if [ "${full}" = false ] && [ "${total}" -gt "${CHECK_BUDGET_SECONDS:-120}" ]; then
  echo "FAIL quick checks took ${total} s, over ${CHECK_BUDGET_SECONDS:-120} s. Slowest: $slow (${slowest} s). Move it to the pre-PR list in .claude/skills/verify-triage-execution/SKILL.md instead of adding time here." >&2
  exit 1
fi
echo "PASS all quick checks (${total} s)"
