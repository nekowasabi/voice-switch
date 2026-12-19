#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d /tmp/vs-wake-merge.XXXXXXXX)
echo "Evidence: ${work}"
git rev-parse HEAD > "${work}/revision"
swift build -c release > "${work}/build.log" 2>&1 || { tail "${work}/build.log"; exit 1; }
bin=${PWD}/.build/release/voice-switch
"${bin}" --vad-selftest > "${work}/doctor.log" 2>&1
sh tests/macos/WakeMerge/run.sh > "${work}/merge.log"
sh tests/macos/SuperwhisperResult/run-direct.sh > "${work}/result.log"
echo "PASS M1-M10 and recording identity"
export HOME="${work}" CFFIXED_USER_HOME="${work}" VOICE_SWITCH_CONFIG="${work}/config.json" SIMULATE_REALTIME=1
printf '%s\n' '{"answers":{},"seconds":8}' > "${work}/fixture.json"
sed "s#__EVIDENCE__#${work}#g" .claude/skills/verify-voice-switch-mac/config.safe.json > "${work}/command.json"
say -v Kyoko -o "${work}/W0.aiff" "音声入力"
say -v Kyoko -o "${work}/W1.aiff" "明日の会議の資料を作って"
count_lines() {
  count=$(awk -v pattern="$1" '$0 ~ pattern {n++} END {print n+0}' "$2")
  test "${count}" = "$3"
}
for id in W0 W1; do
  VOICE_SWITCH_CONFIG="${work}/command.json" "${bin}" --simulate "${work}/${id}.aiff" --triage-fixture "${work}/fixture.json" > "${work}/${id}.log" 2>&1
  grep -q 'heard:' "${work}/${id}.log"
  if [ "${id}" = W0 ]; then
    count_lines '-> wake' "${work}/${id}.log" 1
    mv "${work}/wake.marker" "${work}/W0.marker"
  else
    count_lines '-> wake' "${work}/${id}.log" 0
    test ! -e "${work}/wake.marker"
  fi
  echo "PASS ${id}"
done
cat > "${VOICE_SWITCH_CONFIG}" <<'JSON'
{"wakeWords":["音声入力"],"command":"false","locale":"ja_JP","hangoverMs":200,"maxSeconds":2.5,
 "macOS":{"wakeMerge":true},"dictation":{"superwhisperMode":"replay","endSilenceMs":1200,"startTimeoutMs":3000}}
JSON
for id in W2 W3 W4 W5 W6 W7; do
  text=$(sed -n "s/^\\\$V say ${id} \"\\(.*\\)\"$/\\1/p" .claude/skills/verify-wake-merge/features/wake.md)
  test -n "${text}"
  say -v Kyoko -o "${work}/${id}.aiff" "${text}"
  log=${work}/${id}.log
  "${bin}" --simulate "${work}/${id}.aiff" replay > "${log}" 2>&1
  grep -q 'dictation recognition: complete' "${log}"
  count_lines 'direct recording:|superwhisper handoff:|delivery:' "${log}" 0
  case "${id}" in
    W2)
      count_lines 'phase: waiting' "${log}" 1
      grep -q 'dictation cancelled: nothing said' "${log}"
      count_lines 'phase: recording' "${log}" 0 ;;
    W3|W4|W5)
      count_lines 'dictation started' "${log}" 1
      count_lines 'phase: recording' "${log}" 1
      grep -q 'dictation ended by' "${log}" ;;
    W6|W7)
      count_lines 'dictation started|phase: (recording|waiting)' "${log}" 0 ;;
    *) exit 1 ;;
  esac
  echo "PASS ${id}"
done
