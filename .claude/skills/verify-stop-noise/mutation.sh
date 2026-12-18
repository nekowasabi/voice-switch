#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
v=.claude/skills/verify-stop-noise
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "${work}/${v}" "${work}/tests" "${work}/Sources/voice-switch"
cp "${v}/main.swift" "${v}/run.sh" "${work}/${v}/"
cp tests/core_sources.py "${work}/tests/"
cp Sources/voice-switch/*.swift "${work}/Sources/voice-switch/"
check() {
    rc=0
    sh "$1" > "$2" || rc=$?
    if [ "${rc}" -ne 0 ]; then
        [ "${rc}" -eq 1 ] && grep -q '^FAIL ' "$2" || exit 2
    fi
}
check "${v}/run.sh" "${work}/before"
file="${work}/Sources/voice-switch/MacDictationSession.swift"
sed 's/ || (possibleTransient && (pending || heard))//' Sources/voice-switch/MacDictationSession.swift > "${file}"
check "${work}/${v}/run.sh" "${work}/broken"
for peak in 15 32; do
    pattern="^FAIL ストップ peak=${peak} "
    if grep -q "${pattern}" "${work}/before" || ! grep "${pattern}" "${work}/broken"; then
        echo "壊し版でピーク${peak} の新たな停止失敗を確認できません。" >&2
        exit 2
    fi
done
check "${v}/run.sh" "${work}/after"
cmp "${work}/before" "${work}/after"
echo '壊し版だけでピーク15・32の停止失敗を検出。元の検査結果への復帰を確認。'
