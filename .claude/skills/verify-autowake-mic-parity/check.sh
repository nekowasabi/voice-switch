#!/bin/sh
# Stage 1 check (run on every relevant change, under 60 s).
# Usage: sh .claude/skills/verify-autowake-mic-parity/check.sh [--baseline-only]
set -eu
cd "$(dirname "$0")/../../.."
SKILL=".claude/skills/verify-autowake-mic-parity"
baseline_only=false
if [ "${1:-}" = "--baseline-only" ]; then
  baseline_only=true
fi

if ! command -v everystate >/dev/null 2>&1; then
  echo "FAIL everystate not found on PATH" >&2
  exit 2
fi

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

fail=0

echo "== model: Ideal.cfg (must pass)"
if ! everystate -config "${SKILL}/Ideal.cfg" "${SKILL}/AutoWakeLifecycle.tla"; then
  echo "FAIL Ideal.cfg" >&2
  fail=1
fi

check_finding_repro() {
  mode="$1"
  fault_name="$2"
  invariant="$3"
  cfg="${work}/finding-${mode}-${fault_name}.cfg"
  cat > "${cfg}" <<EOF
INIT Init
NEXT Next
CONSTANT MicMode = "${mode}"
CONSTANT FaultFilter = "${fault_name}"
INVARIANT TypeOK
INVARIANT ${invariant}
EOF
  rc=0
  everystate -config "${cfg}" "${SKILL}/AutoWakeLifecycle.tla" > "${work}/finding-${fault_name}.log" 2>&1 || rc=$?
  if [ "${rc}" -eq 12 ]; then
    echo "PASS finding reproduced: mode=${mode} fault=${fault_name} inv=${invariant} (exit 12)"
  else
    echo "FAIL finding NOT reproduced: mode=${mode} fault=${fault_name} inv=${invariant} (exit ${rc})" >&2
    cat "${work}/finding-${fault_name}.log" >&2
    fail=1
  fi
}

echo "== model: per-finding counterexample reproduction (must exit 12)"
check_finding_repro "legacy" "early_silence" "NoEarlySilence"
check_finding_repro "legacy" "stop_vad_missed" "NoStopVadMiss"
check_finding_repro "legacy" "stop_resumed_drop" "NoStopResumedDrop"
check_finding_repro "legacy" "gate_false_drop" "NoGateFalseDrop"
check_finding_repro "legacy" "merge_garbled" "NoGarbledMerge"
check_finding_repro "legacy" "silero_tail_resumed_drop" "NoSileroTailResumedDrop"
check_finding_repro "legacy" "mid_speech_probe_storm" "NoMidSpeechProbeStorm"
check_finding_repro "legacy" "short_tail_stop_missed" "NoShortTailStopMiss"
check_finding_repro "legacy" "silero_stale_queue" "NoSileroStaleQueue"
check_finding_repro "legacy" "quote_stop_bypass" "NoQuoteStopBypass"
check_finding_repro "legacy" "wait_body_hang" "NoWaitBodyHang"
check_finding_repro "legacy" "silero_permanent_degrade" "NoSileroPermanentDegrade"
check_finding_repro "legacy" "pending_blocks_limit" "NoPendingBlocksLimit"
check_finding_repro "legacy" "stop_tail_hallucination" "NoStopTailHallucination"

if [ "${baseline_only}" = false ]; then
  echo "== model: Current.cfg (must pass)"
  if ! everystate -config "${SKILL}/Current.cfg" "${SKILL}/AutoWakeLifecycle.tla"; then
    echo "FAIL Current.cfg (current code violates MicIndependentAutoWake)" >&2
    fail=1
  fi
fi

echo "== build swift harness"
python3 tests/core_sources.py mac-dictation-session Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice-switch \
  Sources/voice-switch/WakeMerge.swift \
  Sources/voice-switch/LatestRecognition.swift \
  "${SKILL}/harness/main.swift" \
  -o "${work}/autowake-mic-parity"

echo "== harness: --baseline (must pass)"
if ! "${work}/autowake-mic-parity" --baseline; then
  echo "FAIL harness --baseline" >&2
  fail=1
fi

if [ "${baseline_only}" = false ]; then
  echo "== harness: --noisy-mic (must pass)"
  if ! "${work}/autowake-mic-parity" --noisy-mic; then
    echo "FAIL harness --noisy-mic" >&2
    fail=1
  fi

  echo "== source contracts: C1-C6 (must pass)"
  if ! python3 - <<'PY'
import re
import sys
from pathlib import Path

mac = Path("Sources/voice-switch/MacApp.swift").read_text(encoding="utf-8")
gate = Path("Sources/voice-switch/SpeechGate.swift").read_text(encoding="utf-8")
direct = Path("Sources/voice-switch/DirectRecording.swift").read_text(encoding="utf-8")
wake_cap = Path("Sources/voice-switch/WakeCapture.swift").read_text(encoding="utf-8")
sw_modes = Path("Sources/voice-switch/SuperwhisperModes.swift").read_text(encoding="utf-8")
bad = False

def report(cid: str, ok: bool, detail: str) -> None:
    global bad
    print(f"{'PASS' if ok else 'FAIL'} [contract] {cid}: {detail}")
    if not ok:
        bad = True

# C1: Quote guard must cover open quotes on alternatives and never default primaryText==nil to true on isolatedTail.
alt_ok = bool(re.search(r"if\s+useAlternatives\b[^\n]*stopWordRejectedByQuote[^\n]*hasUnclosedQuote", mac))
tail_match = re.search(r"if\s+match\s*==\s*nil,\s*(?:!result\.quoteRejected,\s*)?let\s+tail\s*=\s*isolatedTail[\s\S]{0,400}?let\s+tailInput", mac)
tail_block = tail_match.group(0) if tail_match else ""
tail_ok = bool(tail_block) and ("?? true" not in tail_block) and ("stopWordRejectedByQuote" in tail_block or "quoteRejected" in tail_block)
report("C1", alt_ok and tail_ok, f"altGuard={alt_ok} isolatedTailGuard={tail_ok}")

# C2: endSilence log must read seg.energySilent before closeForDelivery(d) calls seg.reset().
log_after_close = bool(re.search(r"guard\s+closeForDelivery\(d\)\s+else\s*\{\s*continue\s*\}[\s\S]{0,260}?seg\.energySilent", mac))
report("C2", not log_after_close, f"readsEnergySilentAfterCloseForDelivery={log_after_close}")

# C3: !d.heardSpeech must enforce an absolute limit independent of silenceMs.
wait_body_match = re.search(r"if\s+!d\.heardSpeech\s*\{((?:(?!\n\s*continue)[\s\S])*?startTimeoutMs[\s\S]{0,400}?)\n\s*continue", mac)
wait_body_block = wait_body_match.group(1) if wait_body_match else ""
c3_ok = bool(wait_body_block) and ("d.samples.count" in wait_body_block or "maxSeconds" in wait_body_block or "elapsed" in wait_body_block)
report("C3", c3_ok, f"hasAbsoluteLimitInWaitBody={c3_ok}")

# C4: SileroStream must have a recovery path that clears failed = false (beyond the initial field declaration).
c4_ok = len(re.findall(r"\bfailed\s*=\s*false\b", gate)) >= 2
report("C4", c4_ok, f"clearsFailedFlag={c4_ok}")

# C5: playbackSuppressed must not call detectionHPF.reset() on every suppressed frame.
c5_bad = bool(re.search(r"if\s+playbackSuppressed\s*\{\s*detectionHPF\.reset\(\)\s*\}", mac))
report("C5", not c5_bad, f"resetsHPFEverySuppressedFrame={c5_bad}")

# C6: Direct recording stop trimming must read Superwhisper segment timestamps and trim by a stop-cut boundary instead of string match alone.
reads_segments = ('"segments"' in sw_modes) or ('"segments"' in direct)
uses_cut_boundary = any(tok in wake_cap for tok in ("segments", "stopCut", "bodyDuration", "trimStop"))
report("C6", reads_segments and uses_cut_boundary, f"readsSegments={reads_segments} usesCutBoundary={uses_cut_boundary}")

sys.exit(1 if bad else 0)
PY
  then
    echo "FAIL source contracts C1-C6" >&2
    fail=1
  fi
fi

exit "${fail}"