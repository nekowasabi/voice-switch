#!/bin/sh
# Stop-word latency: speech end of the stop word -> hud phase=stopping, and -> "finished by stop word".
# usage: stop-latency.sh <voice-switch binary> <out dir> [runs]
# SIMULATE_CHUNK_MS (default 256) mimics the 16 kHz webcam mic's 4096-sample tap bursts.
set -u
BIN=$1; OUT=$2; RUNS=${3:-3}
mkdir -p "${OUT}"
FIX=${OUT}/fix
mkdir -p "${FIX}"
if [ ! -f "${FIX}/input.aiff" ]; then
  say -v Kyoko -o "${FIX}/lead.aiff" "[[slnc 800]] 音声入力 [[slnc 500]] 今日は天気がいいので公園まで散歩に行こうと思っています [[slnc 400]] 入力ストップ"
  # Stop-word end = lead audio with its trailing silence removed.
  sox "${FIX}/lead.aiff" -r 16000 -c 1 "${FIX}/lead16.wav" reverse silence 1 0.02 0.5% reverse
  sox "${FIX}/lead16.wav" "${FIX}/input.aiff" pad 0 4
fi
END_MS=$(sox --i -D "${FIX}/lead16.wav" | awk '{printf "%d", $1*1000}')
cat > "${OUT}/config.json" <<EOF
{
  "wakeWords": ["音声入力"],
  "locale": "ja_JP",
  "command": "true",
  "stopWords": ["入力ストップ"],
  "hangoverMs": 200, "prerollMs": 300, "minSpeechMs": 300, "vadRatio": 3.0, "vadMinRMS": 0.005,
  "dictation": { "endSilenceMs": 1200, "startTimeoutMs": 3000, "maxSeconds": 60, "excludeBundleIDs": [],
    "superwhisperMode": "vs-verify-none" }
}
EOF
i=1
while [ "${i}" -le "${RUNS}" ]; do
  LOG=${OUT}/run${i}.log
  VOICE_SWITCH_CONFIG=${OUT}/config.json SIMULATE_REALTIME=1 SIMULATE_CHUNK_MS=${SIMULATE_CHUNK_MS:-256} \
    "${BIN}" --simulate "${FIX}/input.aiff" > "${LOG}" 2>&1 &
  pid=$!
  # The fixture is ~12 s; stop the process once the dictation has ended instead of waiting the full 40 s.
  t=0
  while [ "${t}" -lt 25 ] && ! grep -q "dictation finished by stop word\|dictation ended by" "${LOG}"; do sleep 1; t=$((t+1)); done
  sleep 1; kill "${pid}" 2>/dev/null; wait "${pid}" 2>/dev/null
  node "$(dirname "$0")/stop-latency.mjs" "${LOG}" "${END_MS}"
  i=$((i+1))
done
