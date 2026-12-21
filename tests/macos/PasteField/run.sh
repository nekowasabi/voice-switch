#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -module-name voice_switch Sources/voice-switch/PasteField.swift tests/macos/PasteField/main.swift -o "${work}/paste-field"
"${work}/paste-field"
# Every refusal in pasteDictation names its reason in the log: the only bare "return false" is inside refuse().
sed -n '/^func pasteDictation/,/^}/p' Sources/voice-switch/MacApp.swift > "${work}/paste.swift"
silent=$(awk '/return false/ { n++ } END { print n + 0 }' "${work}/paste.swift")
if [ "${silent}" != 1 ] || ! grep -q 'func refuse' "${work}/paste.swift"; then
    echo "FAIL pasteDictation has ${silent} 'return false' lines; every refusal must go through refuse(reason)"
    exit 1
fi
echo "PASS paste refusals: each one logs its reason"
# After a failed merge, once the wake-time app is no longer in front, the text goes to the history and is not pasted.
if ! grep -A 3 'the wake-time app is no longer in front' Sources/voice-switch/MacApp.swift | grep -q 'historyOnly: true'; then
    echo "FAIL the failed-merge fallback pastes into an app the user has left; it must pass historyOnly: true"
    exit 1
fi
echo "PASS failed merge: an app the user left gets no paste"
