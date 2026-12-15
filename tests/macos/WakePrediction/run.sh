#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 tests/core_sources.py segmenter Sources/voice-switch swiftc \
  -module-name voice_switch tests/macos/WakePrediction/main.swift -o "${work}/prediction"
"${work}/prediction"
