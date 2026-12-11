#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py playback-echo Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice_switch tests/macos/PlaybackEchoCanceller/main.swift -o "${work}/playback_echo_test"
"${work}/playback_echo_test"
