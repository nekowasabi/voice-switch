#!/bin/sh
# --send activates the disposable receiver. Use only in a dedicated GUI session.
set -eu
cd "$(dirname "$0")/../../.."
mkdir -p .build
work=$(mktemp -d "${PWD}/.build/ax.XXXXXXXX")
trap 'rm -rf "${work}"' EXIT
export HOME="${work}" CFFIXED_USER_HOME="${work}"
unset TYPESAFE_API_KEY JEV_API_KEY
app="${work}/Receiver.app/Contents"
suffix=$(uuidgen)
mkdir -p "${app}/MacOS"
cat > "${app}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Receiver</string>
<key>CFBundleIdentifier</key><string>local.voice-switch.axcheck.${suffix}</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc tests/voice-control/ax/Receiver.swift -o "${app}/MacOS/Receiver"
python3 tests/core_sources.py segmenter Sources/voice-switch swiftc \
    -module-name VoiceSwitchCore -package-name voice-switch -emit-module -emit-library \
    -emit-module-path "${work}/VoiceSwitchCore.swiftmodule" -o "${work}/libVoiceSwitchCore.dylib"
swiftc -I "${work}" -L "${work}" -lVoiceSwitchCore \
    Sources/voice-switch/VoiceTarget.swift tests/voice-control/ax/main.swift -o "${work}/check"
"${work}/check" "$@"
