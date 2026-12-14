#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work="${PWD}/.build/voice-target"
mkdir -p "${work}/home"
export HOME="${work}/home" CFFIXED_USER_HOME="${work}/home"
unset TYPESAFE_API_KEY JEV_API_KEY
python3 tests/core_sources.py segmenter Sources/voice-switch swiftc \
  -module-name VoiceSwitchCore -package-name voice-switch -enable-testing \
  -emit-module -emit-module-path "${work}/VoiceSwitchCore.swiftmodule" -emit-library -o "${work}/libVoiceSwitchCore.dylib"
swiftc -I "${work}" -L "${work}" -lVoiceSwitchCore \
  Sources/voice-switch/VoiceTarget.swift tests/macos/VoiceTarget/main.swift -o "${work}/check"
"${work}/check" config.example.macos-target.json "${work}"
