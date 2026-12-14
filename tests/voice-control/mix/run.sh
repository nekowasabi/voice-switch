#!/bin/sh
# sh tests/voice-control/mix/run.sh [rounds] [baseline-PlaybackEchoCanceller.swift]
set -eu
cd "$(dirname "$0")/../../.."
rounds=${1:-1}
case "${rounds}" in
  *[!0-9]*|0*|'') echo 'rounds must be a positive integer' >&2; exit 2 ;;
  *) ;;
esac
work=$(mktemp -d "${TMPDIR:-/tmp}/voice-switch-mix.XXXXXXXX")
export HOME="${work}"
inputs=${MIX_INPUTS:-${work}}
if [ -z "${MIX_INPUTS:-}" ]; then
  say -v Kyoko -r 188 -o "${work}/playback.aiff" '音声入力。開発用のチャットに、修正を確認しました、と入れて送信。入力ストップ。続いて次の話題です。'
  say -v Kyoko -r 222 -o "${work}/near.aiff" '[[pbas 35]]音声入力。会議は七時十五分に変更。送らないで。入力ストップ。'
  for name in playback near; do
    afconvert -f WAVE -d LEI16@16000 -c 1 "${work}/${name}.aiff" "${work}/${name}.wav"
  done
fi
printf 'MIX_INPUTS=%s\n' "${inputs}" >&2
shasum -a 256 "${inputs}/playback.wav" "${inputs}/near.wav" >&2

compile() {
  source_file=$1
  binary=$2
  shift 2
  python3 tests/core_sources.py segmenter Sources/voice-switch swiftc -O -j 2 \
    -module-name voice_switch -package-name voice_switch \
    tests/voice-control/mix/main.swift "${source_file}" -o "${work}/${binary}" "$@"
}
compile "${MIX_SOURCE:-Sources/voice-switch/PlaybackEchoCanceller.swift}" current
if [ -n "${2:-}" ]; then compile "$2" base -D LEGACY_CAPTURE; fi
round=1
while [ "${round}" -le "${rounds}" ]; do
  if [ -n "${2:-}" ]; then "${work}/base" "${inputs}" "${round}" base; fi
  "${work}/current" "${inputs}" "${round}" current
  round=$((round + 1))
done
