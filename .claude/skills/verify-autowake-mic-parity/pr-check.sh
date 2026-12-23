#!/bin/sh
# Stage 2 check (run before a PR only): mutant checks and real-binary replay.
# Usage: sh .claude/skills/verify-autowake-mic-parity/pr-check.sh [--mutants-only]
set -eu
cd "$(dirname "$0")/../../.."
SKILL=".claude/skills/verify-autowake-mic-parity"
mutants_only=false
if [ "${1:-}" = "--mutants-only" ]; then
  mutants_only=true
fi

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

run_mutant() {
  name="$1"
  target_file="$2"
  old="$3"
  new="$4"
  flag="${5:---baseline}"
  expect_pattern="${6:-^FAIL }"
  mdir="${work}/${name}"
  mkdir -p "${mdir}"
  cp Sources/voice-switch/*.swift "${mdir}/"
  python3 - "${mdir}/${target_file}" "${old}" "${new}" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
old, new = sys.argv[2], sys.argv[3]
s = p.read_text()
assert s.count(old) == 1, f"{p.name}: expected 1 match for {old!r}, got {s.count(old)}"
p.write_text(s.replace(old, new, 1))
PY
  python3 tests/core_sources.py mac-dictation-session "${mdir}" swiftc \
    -module-name voice_switch -package-name voice-switch \
    "${mdir}/WakeMerge.swift" \
    "${mdir}/LatestRecognition.swift" \
    "${SKILL}/harness/main.swift" \
    -o "${work}/${name}-bin"
  if "${work}/${name}-bin" "${flag}" > "${work}/${name}.log" 2>&1; then
    echo "FAIL mutant ${name} was NOT caught by ${flag}" >&2
    cat "${work}/${name}.log" >&2
    exit 1
  fi
  if ! grep -qE "${expect_pattern}" "${work}/${name}.log"; then
    echo "FAIL mutant ${name} failed for unexpected reason (expected ${expect_pattern})" >&2
    cat "${work}/${name}.log" >&2
    exit 1
  fi
  echo "PASS mutant ${name} caught by ${flag} (${expect_pattern})"
  grep -E "${expect_pattern}" "${work}/${name}.log" | head -n 3
}

echo "== mutant checks"
run_mutant "break-wakemerge" "WakeMerge.swift" \
  'if !complete && transcript.hasPrefix(prefix) { return transcript }' \
  'return prefix + transcript' \
  "--baseline" \
  '^FAIL \[baseline\] V5:'

run_mutant "break-zero-duration-guard" "StopWordDetector.swift" \
  'let zeroDurationMinSilenceSamples = Int(rate) * 90 / 1000' \
  'let zeroDurationMinSilenceSamples = 0' \
  "--baseline" \
  '^FAIL \[baseline\] V6:'

run_mutant "break-segmenter-silero" "Segmenter.swift" \
  'let sileroVoice = !playback && detectedVoice' \
  'let sileroVoice = false' \
  "--noisy-mic" \
  '^FAIL \[noisy-mic\] V1:'

if [ "${mutants_only}" = true ]; then
  exit 0
fi

echo "== real binary replay"
swift build -c release --product voice-switch
python3 -B tests/voice-control/replay.py \
  --case separate --case auto-room-stop \
  --audio-dir .build/autowake-mic-parity-audio