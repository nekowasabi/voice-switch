#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
swiftc Sources/voice-switch/SuperwhisperModes.swift tests/macos/SuperwhisperResult/direct.swift -o "${work}/direct"
"${work}/direct"
swiftc -emit-module -emit-library -module-name VoiceSwitchCore -emit-module-path "${work}/VoiceSwitchCore.swiftmodule" \
  Sources/voice-switch/SuperwhisperModes.swift -o "${work}/libVoiceSwitchCore.dylib"
swiftc -I "${work}" -L "${work}" -lVoiceSwitchCore Sources/voice-switch/DirectRecording.swift \
  tests/macos/SuperwhisperResult/recording.swift -o "${work}/recording"
"${work}/recording"
