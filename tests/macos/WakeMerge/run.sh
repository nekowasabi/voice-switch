#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py segmenter Sources/voice-switch swiftc -package-name voice-switch Sources/voice-switch/WakeMerge.swift \
  tests/macos/WakeMerge/main.swift -o "${work}/merge"
"${work}/merge"
