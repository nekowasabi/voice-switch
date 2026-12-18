#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
v=.claude/skills/verify-stop-noise
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc --version
python3 tests/core_sources.py mac-dictation-session Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice-switch "${v}/main.swift" -o "${work}/check"
"${work}/check"
