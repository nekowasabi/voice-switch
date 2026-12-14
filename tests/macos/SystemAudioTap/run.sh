#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
swiftc -swift-version 5 Sources/voice-switch/SystemAudioTap.swift tests/macos/SystemAudioTap/FakeAudio.swift \
    tests/macos/SystemAudioTap/main.swift -o "${work}/tap"
# Refuse to run if a new CoreAudio call bypasses the fake device.
nm -u "${work}/tap" > "${work}/imports"
if grep -E '_Audio(Hardware|Device|Object)' "${work}/imports"; then
    echo "FAIL: live device calls in SystemAudioTap test" >&2
    exit 1
fi
"${work}/tap"
