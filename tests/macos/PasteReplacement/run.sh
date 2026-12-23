#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
swiftc Sources/voice-switch/SuperwhisperModes.swift tests/macos/PasteReplacement/main.swift -o "${work}/paste-replacement"
"${work}/paste-replacement"
