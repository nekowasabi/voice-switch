#!/bin/sh
# Require the model without rebaseFloorAfterNoWake at a maxSeconds end to fail the liveness property in a scratch copy.
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work}"' 0
awk '
    index($0, "floorHigh\047 = (fh1 \\/ (a >= MaxAge") { sub(/=.*/, "= fh1"); changed++ }
    { print }
    END { if (changed != 1) exit 1 }
' "${dir}/HudNoise.tla" > "${work}/HudNoise.tla"
status=0
sh "${dir}/check.sh" "${work}/HudNoise.tla" > "${work}/check.log" 2>&1 || status=$?
if [ "${status}" -ne 0 ] && grep -Fq 'Temporal properties were violated' "${work}/check.log"; then
    echo '再調整を外した写しで HudHidesWhenNobodyTalks の違反を検出: pass'
    exit 0
fi
cat "${work}/check.log"
echo '再調整を外した写しで必要な違反を検出できない: fail' >&2
exit 1
